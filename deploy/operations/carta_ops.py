#!/usr/bin/env python3
from __future__ import annotations

import argparse
import datetime as dt
import fcntl
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time


REQUIRED_SERVICES = ("proxy", "frontend", "backend", "redis")


def host_env_path() -> Path:
    candidates = sorted(Path("/etc").glob("*/host.env"))
    if len(candidates) != 1:
        raise RuntimeError(f"expected exactly one Carta host environment, found {len(candidates)}")
    return candidates[0]


def read_host_env() -> dict[str, str]:
    values: dict[str, str] = {}
    for line in host_env_path().read_text().splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        key, separator, value = line.partition("=")
        if not separator or not key:
            raise RuntimeError(f"invalid host environment line: {line}")
        values[key] = value
    return values


def run(
    args: list[str],
    *,
    capture: bool = False,
    check: bool = True,
    timeout: int | None = None,
) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        args,
        check=check,
        text=True,
        capture_output=capture,
        timeout=timeout,
    )


def aws(env: dict[str, str], args: list[str], *, check: bool = True) -> subprocess.CompletedProcess[str]:
    command = ["/snap/bin/aws", *args, "--region", env["AWS_REGION"]]
    return run(command, capture=True, check=check, timeout=30)


def publish_metric(env: dict[str, str], name: str, value: int, unit: str = "Count") -> None:
    aws(
        env,
        [
            "cloudwatch",
            "put-metric-data",
            "--namespace",
            f"{env['METRICS_PREFIX']}/Host",
            "--metric-name",
            name,
            "--dimensions",
            f"Environment={env['ENVIRONMENT']}",
            "--value",
            str(value),
            "--unit",
            unit,
        ],
    )


def command_health(_: argparse.Namespace) -> None:
    env = read_host_env()
    app_name = env["PROJECT_NAME"].removesuffix("-studio")
    failures = 0
    for service in REQUIRED_SERVICES:
        result = run(
            [
                "docker",
                "ps",
                "-q",
                "--filter",
                f"label=com.docker.compose.project={app_name}",
                "--filter",
                f"label=com.docker.compose.service={service}",
            ],
            capture=True,
        )
        container_ids = [value for value in result.stdout.splitlines() if value]
        if not container_ids:
            print(f"Missing running container: {service}", file=sys.stderr)
            failures += 1
            continue
        for container_id in container_ids:
            health = run(
                [
                    "docker",
                    "inspect",
                    "--format",
                    "{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}",
                    container_id,
                ],
                capture=True,
            ).stdout.strip()
            if health not in {"healthy", "none"}:
                print(f"Unhealthy container: {service} ({health})", file=sys.stderr)
                failures += 1

    mount = run(
        ["findmnt", "-rn", "-M", f"/var/lib/{app_name}/redis", "-o", "LABEL"],
        capture=True,
        check=False,
    )
    if mount.returncode != 0 or mount.stdout.strip() != env["REDIS_LABEL"]:
        print("Redis data volume is not mounted", file=sys.stderr)
        failures += 1

    publish_metric(env, "HostChecksFailed", failures)
    if failures:
        raise SystemExit(1)


def command_cert_metric(_: argparse.Namespace) -> None:
    env = read_host_env()
    certificate = Path(
        f"/etc/letsencrypt/live/{env['SERVER_NAME']}/fullchain.pem"
    )
    if not certificate.exists():
        return
    end_date = run(
        ["openssl", "x509", "-enddate", "-noout", "-in", str(certificate)],
        capture=True,
    ).stdout.strip().partition("=")[2]
    expires_at = dt.datetime.strptime(end_date, "%b %d %H:%M:%S %Y %Z")
    expires_at = expires_at.replace(tzinfo=dt.UTC)
    days = max(0, int((expires_at - dt.datetime.now(dt.UTC)).total_seconds() // 86400))
    publish_metric(env, "CertDaysToExpiry", days)


def command_reload_proxy(_: argparse.Namespace) -> None:
    env = read_host_env()
    app_name = env["PROJECT_NAME"].removesuffix("-studio")
    run(["docker", "exec", f"{app_name}-proxy", "nginx", "-t"])
    run(["docker", "exec", f"{app_name}-proxy", "nginx", "-s", "reload"])


def log_deploy_failure(env: dict[str, str]) -> None:
    timestamp = int(time.time() * 1000)
    log_group = f"/{env['PROJECT_NAME']}/{env['ENVIRONMENT']}/deploy"
    stream = f"deploys-{dt.datetime.now(dt.UTC):%Y-%m-%d}"
    result = aws(
        env,
        ["logs", "create-log-stream", "--log-group-name", log_group, "--log-stream-name", stream],
        check=False,
    )
    if result.returncode != 0 and "ResourceAlreadyExistsException" not in result.stderr:
        print(f"WARNING: could not create deployment log stream: {result.stderr}", file=sys.stderr)
    result = aws(
        env,
        [
            "logs",
            "put-log-events",
            "--log-group-name",
            log_group,
            "--log-stream-name",
            stream,
            "--log-events",
            json.dumps([{"timestamp": timestamp, "message": "CARTA_DEPLOY_FAILED"}]),
        ],
        check=False,
    )
    if result.returncode != 0:
        print(f"WARNING: could not publish launcher failure: {result.stderr}", file=sys.stderr)


def safe_extract(archive: Path, destination: Path) -> None:
    destination = destination.resolve()
    with tarfile.open(archive, "r:gz") as bundle:
        for member in bundle.getmembers():
            target = (destination / member.name).resolve()
            if target != destination and destination not in target.parents:
                raise RuntimeError(f"unsafe deployment archive path: {member.name}")
            if member.issym() or member.islnk():
                raise RuntimeError(f"deployment archive links are not allowed: {member.name}")
        bundle.extractall(destination, filter="data")


def command_launcher(args: argparse.Namespace) -> None:
    env = read_host_env()
    app_name = env["PROJECT_NAME"].removesuffix("-studio")
    deploy_root = Path(f"/opt/{app_name}")
    deploy_lock = Path(f"/var/lock/{app_name}-deploy.lock")
    expected_prefix = f"releases/{env['ENVIRONMENT']}/"
    version_pattern = r"v[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.]+)?\.json"
    if not re.fullmatch(rf"{re.escape(expected_prefix)}{version_pattern}", args.release_key):
        raise RuntimeError(f"release key must be under {expected_prefix}")

    deploy_lock.parent.mkdir(parents=True, exist_ok=True)
    with deploy_lock.open("w") as lock_file:
        try:
            fcntl.flock(lock_file, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise RuntimeError("another deploy is running") from error

        work = Path(tempfile.mkdtemp(prefix="tmp.", dir=deploy_root))
        success = False
        try:
            manifest_path = work / "manifest.json"
            aws(
                env,
                [
                    "s3api",
                    "get-object",
                    "--bucket",
                    env["RELEASE_BUCKET"],
                    "--key",
                    args.release_key,
                    "--version-id",
                    args.release_version_id,
                    str(manifest_path),
                ],
            )
            manifest = json.loads(manifest_path.read_text())
            config_version = manifest["deploymentConfig"]["version"]
            expected_sha = manifest["deploymentConfig"]["sha256"]
            if not re.fullmatch(r"[0-9a-f]{12}", config_version):
                raise RuntimeError("manifest deployment config version is invalid")
            if not re.fullmatch(r"[0-9a-f]{64}", expected_sha):
                raise RuntimeError("manifest deployment config checksum is invalid")
            config_archive = work / "config.tar.gz"
            aws(
                env,
                [
                    "s3api",
                    "get-object",
                    "--bucket",
                    env["RELEASE_BUCKET"],
                    "--key",
                    f"{expected_prefix}config/{config_version}.tar.gz",
                    str(config_archive),
                ],
            )
            actual_sha = hashlib.sha256(config_archive.read_bytes()).hexdigest()
            if actual_sha != expected_sha:
                raise RuntimeError("deployment config checksum mismatch")

            config_dir = deploy_root / "config" / config_version
            if config_dir.exists():
                shutil.rmtree(config_dir)
            config_dir.mkdir(parents=True)
            safe_extract(config_archive, config_dir)
            deploy_script = config_dir / "deploy.py"
            if not deploy_script.exists():
                deploy_script = config_dir / "deploy.sh"
            deploy_args = [
                str(deploy_script),
                str(manifest_path),
                args.release_key,
                args.release_version_id,
                *args.deploy_flags,
            ]
            run(deploy_args)
            success = True
        finally:
            if not success:
                log_deploy_failure(env)
            shutil.rmtree(work, ignore_errors=True)


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(prog="carta-ops")
    subparsers = parser.add_subparsers(dest="command", required=True)
    subparsers.add_parser("health").set_defaults(function=command_health)
    subparsers.add_parser("cert-metric").set_defaults(function=command_cert_metric)
    subparsers.add_parser("reload-proxy", help="reload the Nginx container after certificate renewal").set_defaults(
        function=command_reload_proxy
    )
    launcher = subparsers.add_parser("launcher")
    launcher.add_argument("release_key")
    launcher.add_argument("release_version_id")
    launcher.add_argument("deploy_flags", nargs=argparse.REMAINDER)
    launcher.set_defaults(function=command_launcher)
    return parser.parse_args()


def main() -> int:
    if Path(sys.argv[0]).name == "carta-proxy":
        command_reload_proxy(argparse.Namespace())
        return 0
    args = parse_args()
    args.function(args)
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (OSError, RuntimeError, subprocess.CalledProcessError, KeyError, ValueError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        raise SystemExit(1)
