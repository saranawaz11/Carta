#!/usr/bin/env python3
from __future__ import annotations

import argparse
import datetime as dt
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time


HERE = Path(__file__).resolve().parent
AWS = Path("/snap/bin/aws")


class DeploymentError(RuntimeError):
    pass


def host_env_path() -> Path:
    candidates = sorted(Path("/etc").glob("*/host.env"))
    if len(candidates) != 1:
        raise DeploymentError(f"expected exactly one Carta host environment, found {len(candidates)}")
    return candidates[0]


def read_host_env() -> dict[str, str]:
    values: dict[str, str] = {}
    for line in host_env_path().read_text().splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        key, separator, value = line.partition("=")
        if not separator:
            raise DeploymentError(f"invalid host environment line: {line}")
        values[key] = value
    return values


def run(
    args: list[str],
    *,
    input_text: str | None = None,
    check: bool = True,
    capture: bool = True,
    env: dict[str, str] | None = None,
) -> subprocess.CompletedProcess[str]:
    result = subprocess.run(
        args,
        input=input_text,
        text=True,
        capture_output=capture,
        env=env,
    )
    if check and result.returncode != 0:
        stderr = result.stderr.strip() if capture else ""
        raise DeploymentError(stderr or f"command failed: {' '.join(args[:3])}")
    return result


def aws(env: dict[str, str], args: list[str], *, check: bool = True) -> subprocess.CompletedProcess[str]:
    return run(
        [str(AWS), *args, "--region", env["AWS_REGION"]],
        check=check,
    )


def log(
    env: dict[str, str],
    key: str,
    version_id: str,
    message: str,
) -> None:
    now = dt.datetime.now(dt.UTC)
    timestamp = int(now.timestamp() * 1000)
    print(f"{now:%Y-%m-%dT%H:%M:%SZ} {message}", flush=True)
    state = Path(f"/var/lib/{env['PROJECT_NAME'].removesuffix('-studio')}")
    state.mkdir(parents=True, exist_ok=True)
    with (state / "deployments.jsonl").open("a") as stream:
        stream.write(
            json.dumps(
                {
                    "time": f"{now:%Y-%m-%dT%H:%M:%SZ}",
                    "key": key,
                    "versionId": version_id,
                    "msg": message,
                }
            )
            + "\n"
        )
    log_group = f"/{env['PROJECT_NAME']}/{env['ENVIRONMENT']}/deploy"
    stream_name = f"deploys-{now:%Y-%m-%d}"
    result = aws(
        env,
        ["logs", "create-log-stream", "--log-group-name", log_group, "--log-stream-name", stream_name],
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
            stream_name,
            "--log-events",
            json.dumps([{"timestamp": timestamp, "message": message}]),
        ],
        check=False,
    )
    if result.returncode != 0:
        print(f"WARNING: could not publish deployment log: {result.stderr}", file=sys.stderr)


def validate_manifest(env: dict[str, str], manifest: dict, key: str) -> None:
    registry = f"{env['ACCOUNT_ID']}.dkr.ecr.{env['AWS_REGION']}.amazonaws.com"
    expected_repositories = {
        service: f"{registry}/{env['PROJECT_NAME']}-{service}"
        for service in ("frontend", "backend")
    }
    if manifest.get("schemaVersion") != 1:
        raise DeploymentError("unsupported manifest schemaVersion")
    if not re.fullmatch(r"[0-9a-f]{40}", manifest.get("sourceCommit", "")):
        raise DeploymentError("manifest source commit is invalid")
    if manifest.get("environment") != env["ENVIRONMENT"]:
        raise DeploymentError("manifest environment differs from host")
    if key != f"releases/{env['ENVIRONMENT']}/{manifest.get('release')}.json":
        raise DeploymentError("manifest key does not match release and environment")
    for service, expected_repository in expected_repositories.items():
        image = manifest.get("images", {}).get(service, {})
        if image.get("repository") != expected_repository:
            raise DeploymentError(f"{service} repository differs from host registry")
        if not re.fullmatch(r"sha256:[0-9a-f]{64}", image.get("digest", "")):
            raise DeploymentError(f"{service} image digest is invalid")
    config = manifest.get("deploymentConfig", {})
    if not re.fullmatch(r"[0-9a-f]{12}", config.get("version", "")):
        raise DeploymentError("deployment config version is invalid")
    if not re.fullmatch(r"[0-9a-f]{64}", config.get("sha256", "")):
        raise DeploymentError("deployment config checksum is invalid")
    if not re.fullmatch(r"[0-9a-f]{12,40}", manifest.get("migration", {}).get("revision", "")):
        raise DeploymentError("migration revision is invalid")


def pull_images(env: dict[str, str], manifest: dict) -> tuple[str, str]:
    registry = f"{env['ACCOUNT_ID']}.dkr.ecr.{env['AWS_REGION']}.amazonaws.com"
    password = aws(env, ["ecr", "get-login-password"]).stdout
    run(
        ["docker", "login", "--username", "AWS", "--password-stdin", registry],
        input_text=password,
    )
    digests: dict[str, str] = {}
    for service in ("frontend", "backend"):
        repository = manifest["images"][service]["repository"]
        digest = manifest["images"][service]["digest"]
        found = aws(
            env,
            [
                "ecr",
                "batch-get-image",
                "--repository-name",
                f"{env['PROJECT_NAME']}-{service}",
                "--image-ids",
                f"imageDigest={digest}",
                "--query",
                "images[0].imageId.imageDigest",
                "--output",
                "text",
            ],
        ).stdout.strip()
        if found != digest:
            raise DeploymentError(f"{service} digest {digest} is not in ECR")
        reference = f"{repository}@{digest}"
        run(["docker", "pull", reference])
        inspected = run(
            [
                "docker",
                "image",
                "inspect",
                reference,
                "--format",
                "{{range .RepoDigests}}{{println .}}{{end}}",
            ]
        ).stdout.splitlines()
        if reference not in inspected:
            raise DeploymentError(f"{service} pulled image digest mismatch")
        digests[service] = reference
    return digests["frontend"], digests["backend"]


def write_secret_env(env: dict[str, str]) -> None:
    app_name = env["PROJECT_NAME"].removesuffix("-studio")
    target_dir = Path(f"/etc/{app_name}")
    target_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
    backend_values: list[str] = []
    frontend_values: list[str] = []
    secret_names = {
        "database-url": "DATABASE_URL",
        "openai-api-key": "OPENAI_API_KEY",
        "clerk-secret-key": "CLERK_SECRET_KEY",
    }
    for secret_name, variable_name in secret_names.items():
        value = aws(
            env,
            [
                "secretsmanager",
                "get-secret-value",
                "--secret-id",
                f"{env['PROJECT_NAME']}/{env['ENVIRONMENT']}/{secret_name}",
                "--query",
                "SecretString",
                "--output",
                "text",
            ],
        ).stdout.rstrip("\n")
        backend_values.append(f"{variable_name}={value}")
        if variable_name == "CLERK_SECRET_KEY":
            frontend_values.append(f"{variable_name}={value}")

    for destination, values in (
        (target_dir / "backend.env", backend_values),
        (target_dir / "frontend.env", frontend_values),
    ):
        descriptor, temporary = tempfile.mkstemp(prefix=f".{destination.name}.", dir=target_dir)
        try:
            os.fchmod(descriptor, 0o600)
            with os.fdopen(descriptor, "w") as stream:
                stream.write("\n".join(values) + "\n")
            os.replace(temporary, destination)
        finally:
            if os.path.exists(temporary):
                os.unlink(temporary)


def compose_environment(env: dict[str, str], frontend_image: str, backend_image: str) -> dict[str, str]:
    issuers = json.loads((HERE / "clerk-issuers.json").read_text())
    issuer = issuers.get(env["ENVIRONMENT"])
    if not isinstance(issuer, str) or not issuer.startswith("https://"):
        raise DeploymentError(f"Clerk issuer is missing for {env['ENVIRONMENT']}")
    process_env = os.environ.copy()
    process_env.update(
        {
            "PROJECT_NAME": env["PROJECT_NAME"],
            "APP_NAME": env["PROJECT_NAME"].removesuffix("-studio"),
            "ENVIRONMENT": env["ENVIRONMENT"],
            "AWS_REGION": env["AWS_REGION"],
            "SERVER_NAME": env["SERVER_NAME"],
            "CLERK_ISSUER": issuer,
            "CONFIG_DIR": str(HERE),
            "NGINX_TEMPLATE_NAME": "https.conf.template",
            "FRONTEND_IMAGE": frontend_image,
            "BACKEND_IMAGE": backend_image,
            "PATH": os.environ.get("PATH", "") + ":/snap/bin",
        }
    )
    return process_env


def compose_command(env: dict[str, str], *args: str) -> list[str]:
    return [
        "docker",
        "compose",
        "--project-name",
        env["PROJECT_NAME"].removesuffix("-studio"),
        "-f",
        str(HERE / "docker-compose.yml"),
        *args,
    ]


def wait_for(description: str, command: list[str], env: dict[str, str]) -> None:
    for _ in range(30):
        result = run(command, check=False, capture=True, env=env)
        if result.returncode == 0:
            return
        time.sleep(5)
    raise DeploymentError(f"timed out waiting for {description}")


def deploy(args: argparse.Namespace) -> None:
    env = read_host_env()
    manifest = json.loads(args.manifest.read_text())
    validate_manifest(env, manifest, args.key)
    cert = Path(f"/etc/letsencrypt/live/{env['SERVER_NAME']}")
    if not (cert / "fullchain.pem").is_file() or not (cert / "privkey.pem").is_file():
        raise DeploymentError("TLS certificate is missing; run the Ansible site playbook with certbot_email")

    log(env, args.key, args.version_id, f"START release={manifest['release']} env={env['ENVIRONMENT']}")

    frontend_image, backend_image = pull_images(env, manifest)
    write_secret_env(env)
    process_env = compose_environment(env, frontend_image, backend_image)

    target_revision = manifest["migration"]["revision"]
    current = run(
        compose_command(env, "run", "--rm", "--no-deps", "-T", "backend", "alembic", "current"),
        check=False,
        capture=True,
        env=process_env,
    )
    if "Can't locate revision" in current.stdout + current.stderr:
        if not args.accept_newer_schema:
            raise DeploymentError("database is newer than this release; verify compatibility and use --accept-newer-schema")
        log(env, args.key, args.version_id, "WARN database schema is ahead of this release; skipping migration")
    else:
        if (
            manifest.get("migration", {}).get("compatibleWithPrevious") is not True
            and not args.accept_incompatible
        ):
            raise DeploymentError(
                "migration is not backward compatible; verify a Neon backup and use --accept-incompatible"
            )
        run(
            compose_command(env, "run", "--rm", "--no-deps", "-T", "backend", "alembic", "upgrade", "head"),
            capture=True,
            env=process_env,
        )
        after = run(
            compose_command(env, "run", "--rm", "--no-deps", "-T", "backend", "alembic", "current"),
            capture=True,
            env=process_env,
        )
        if target_revision not in after.stdout:
            raise DeploymentError(f"database revision does not match manifest revision {target_revision}")

    run(compose_command(env, "up", "-d", "--remove-orphans"), capture=True, env=process_env)
    wait_for(
        "redis",
        compose_command(env, "exec", "-T", "redis", "redis-cli", "ping"),
        process_env,
    )
    curl = [
        "curl",
        "-fsS",
        "--resolve",
        f"{env['SERVER_NAME']}:443:127.0.0.1",
    ]
    wait_for("frontend through proxy", [*curl, f"https://{env['SERVER_NAME']}/", "-o", "/dev/null"], process_env)
    wait_for(
        "backend readiness through proxy",
        [*curl, f"https://{env['SERVER_NAME']}/api/ready", "-o", "/dev/null"],
        process_env,
    )

    state_dir = Path(f"/var/lib/{env['PROJECT_NAME'].removesuffix('-studio')}/state")
    state_dir.mkdir(parents=True, exist_ok=True)
    current_state = state_dir / "current.json"
    if current_state.exists():
        (state_dir / "previous.json").write_text(current_state.read_text())
    current_state.write_text(
        json.dumps(
            {
                "key": args.key,
                "versionId": args.version_id,
                "release": manifest["release"],
                "deployedAt": f"{dt.datetime.now(dt.UTC):%Y-%m-%dT%H:%M:%SZ}",
            }
        )
        + "\n"
    )
    log(env, args.key, args.version_id, f"SUCCESS release={manifest['release']} mode=https")


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("manifest", type=Path)
    parser.add_argument("key")
    parser.add_argument("version_id")
    parser.add_argument("--accept-newer-schema", action="store_true")
    parser.add_argument("--accept-incompatible", action="store_true")
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    env = read_host_env()
    try:
        deploy(args)
    except (
        DeploymentError,
        KeyError,
        OSError,
        ValueError,
        json.JSONDecodeError,
        subprocess.SubprocessError,
    ) as error:
        log(env, args.key, args.version_id, f"FAILED {error}")
        print(f"ERROR: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
