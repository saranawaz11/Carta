#!/usr/bin/env python3
from __future__ import annotations

import argparse
import datetime as dt
import gzip
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tarfile
import tempfile


ROOT = Path(__file__).resolve().parents[2]
AWS = "aws"


class ReleaseError(RuntimeError):
    pass


def run(
    args: list[str],
    *,
    cwd: Path | None = ROOT,
    input_text: str | None = None,
    check: bool = True,
    capture: bool = True,
) -> subprocess.CompletedProcess[str]:
    result = subprocess.run(
        args,
        cwd=cwd,
        input=input_text,
        text=True,
        capture_output=capture,
    )
    if check and result.returncode != 0:
        stderr = result.stderr.strip() if capture else ""
        raise ReleaseError(stderr or f"command failed: {' '.join(args[:3])}")
    return result


def read_public_env(environment: str) -> dict[str, str]:
    path = ROOT / "deploy" / "env" / f"{environment}.public.env"
    values: dict[str, str] = {}
    for line in path.read_text().splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        key, separator, value = line.partition("=")
        if not separator:
            raise ReleaseError(f"invalid public environment line: {line}")
        values[key] = value
    return values


def project_name() -> str:
    app_env = ROOT / "deploy" / "config" / "app.env"
    values = read_env_file(app_env)
    project = values.get("PROJECT_NAME", "")
    if not re.fullmatch(r"[a-z0-9]+(-[a-z0-9]+)*", project):
        raise ReleaseError("deployment project name is invalid")
    return project


def read_env_file(path: Path) -> dict[str, str]:
    values: dict[str, str] = {}
    for line in path.read_text().splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        key, separator, value = line.partition("=")
        if separator:
            values[key] = value
    return values


def aws(env: dict[str, str], args: list[str], *, check: bool = True) -> subprocess.CompletedProcess[str]:
    return run([AWS, *args, "--region", env["AWS_REGION"]], check=check)


def put_once(bucket: str, key: str, source: Path, env: dict[str, str]) -> str:
    result = aws(
        env,
        [
            "s3api",
            "put-object",
            "--bucket",
            bucket,
            "--key",
            key,
            "--body",
            str(source),
            "--if-none-match",
            "*",
            "--query",
            "VersionId",
            "--output",
            "text",
        ],
        check=False,
    )
    if result.returncode == 0:
        return result.stdout.strip()
    if "PreconditionFailed" in result.stderr:
        return "EXISTS"
    raise ReleaseError(result.stderr.strip())


def write_output(name: str, value: str) -> None:
    output = os.environ.get("GITHUB_OUTPUT")
    if not output:
        return
    if "\n" in value or "\r" in value:
        raise ReleaseError(f"cannot emit multiline value for GitHub output {name}")
    with Path(output).open("a") as stream:
        stream.write(f"{name}={value}\n")


def emit_outputs(manifest: dict, version_id: str, image_tag: str, key: str) -> None:
    write_output("release", manifest["release"])
    write_output("source_commit", manifest["sourceCommit"])
    write_output("manifest_key", key)
    write_output("manifest_version_id", version_id)
    write_output("frontend_digest", manifest["images"]["frontend"]["digest"])
    write_output("backend_digest", manifest["images"]["backend"]["digest"])
    write_output("image_tag", image_tag)


def validate_manifest(
    manifest: dict,
    *,
    environment: str,
    version: str,
    commit: str,
    compatible: bool,
    project: str,
    registry: str,
) -> None:
    if manifest.get("schemaVersion") != 1:
        raise ReleaseError("stored manifest has an unsupported schema")
    if not re.fullmatch(r"[0-9a-f]{40}", manifest.get("sourceCommit", "")):
        raise ReleaseError("stored manifest has an invalid source commit")
    if (
        manifest.get("release") != version
        or manifest.get("environment") != environment
        or manifest.get("sourceCommit") != commit
        or manifest.get("migration", {}).get("compatibleWithPrevious") is not compatible
    ):
        raise ReleaseError("stored manifest does not match this release, environment, commit, or compatibility decision")
    for service in ("frontend", "backend"):
        image = manifest.get("images", {}).get(service, {})
        if image.get("repository") != f"{registry}/{project}-{service}":
            raise ReleaseError(f"stored manifest has an unexpected {service} repository")
        if not re.fullmatch(r"sha256:[0-9a-f]{64}", image.get("digest", "")):
            raise ReleaseError(f"stored manifest has an invalid {service} digest")
    config = manifest.get("deploymentConfig", {})
    if not re.fullmatch(r"[0-9a-f]{12}", config.get("version", "")):
        raise ReleaseError("stored manifest has an invalid deployment config version")
    if not re.fullmatch(r"[0-9a-f]{64}", config.get("sha256", "")):
        raise ReleaseError("stored manifest has an invalid deployment config checksum")
    if not re.fullmatch(r"[0-9a-f]{12,40}", manifest.get("migration", {}).get("revision", "")):
        raise ReleaseError("stored manifest has an invalid migration revision")


def validate_published_images(env: dict[str, str], manifest: dict, project: str) -> None:
    for service in ("frontend", "backend"):
        digest = manifest["images"][service]["digest"]
        found = aws(
            env,
            [
                "ecr",
                "describe-images",
                "--repository-name",
                f"{project}-{service}",
                "--image-ids",
                f"imageDigest={digest}",
                "--query",
                "imageDetails[0].imageDigest",
                "--output",
                "text",
            ],
            check=False,
        ).stdout.strip()
        if found != digest:
            raise ReleaseError(f"stored manifest references an unavailable {service} image digest")


def add_tar_member(archive: tarfile.TarFile, source: Path, relative: Path) -> None:
    info = archive.gettarinfo(str(source), arcname=str(relative).replace(os.sep, "/"))
    info.uid = 0
    info.gid = 0
    info.uname = ""
    info.gname = ""
    info.mtime = 0
    if info.isdir():
        info.mode = 0o755
        archive.addfile(info)
        return
    info.mode = 0o755 if source.stat().st_mode & 0o111 else 0o644
    with source.open("rb") as content:
        archive.addfile(info, content)


def build_config_archive(destination: Path) -> None:
    config_dir = ROOT / "deploy" / "config"
    with destination.open("wb") as raw:
        with gzip.GzipFile(fileobj=raw, mode="wb", mtime=0, filename="") as compressed:
            with tarfile.open(fileobj=compressed, mode="w") as archive:
                add_tar_member(archive, config_dir, Path("."))
                for path in sorted(config_dir.rglob("*"), key=lambda value: value.as_posix()):
                    if "__pycache__" in path.parts or path.suffix == ".pyc":
                        continue
                    add_tar_member(archive, path, path.relative_to(config_dir))


def object_absent_error(result: subprocess.CompletedProcess[str]) -> bool:
    return any(token in result.stderr for token in ("Not Found", "404", "NoSuchKey"))


def resolve_digest(env: dict[str, str], repository: str, tag: str) -> str:
    digest = aws(
        env,
        [
            "ecr",
            "describe-images",
            "--repository-name",
            repository,
            "--image-ids",
            f"imageTag={tag}",
            "--query",
            "imageDetails[0].imageDigest",
            "--output",
            "text",
        ],
    ).stdout.strip()
    if not digest or digest == "None":
        raise ReleaseError(f"image tag not found: {repository}:{tag}")
    return digest


def publish(args: argparse.Namespace) -> None:
    if args.compatibility not in {"true", "false"}:
        raise ReleaseError("migration-compatible must be explicitly true or false")
    if args.environment not in {"dev", "prod"}:
        raise ReleaseError("environment must be dev or prod")
    env = read_public_env(args.environment)
    for variable in ("AWS_REGION", "AWS_DEFAULT_REGION"):
        selected_region = os.environ.get(variable)
        if selected_region and selected_region != env["AWS_REGION"]:
            raise ReleaseError(
                f"{variable}={selected_region} differs from {args.environment} configuration {env['AWS_REGION']}"
            )
    project = project_name()
    if not re.fullmatch(r"v\d+\.\d+\.\d+(-[0-9A-Za-z.]+)?", args.version):
        raise ReleaseError("version must look like v1.0.0")
    if run(["git", "status", "--porcelain"]).stdout.strip():
        raise ReleaseError("git working tree is not clean")

    account = aws(env, ["sts", "get-caller-identity", "--query", "Account", "--output", "text"]).stdout.strip()
    if account != env["AWS_ACCOUNT_ID"]:
        raise ReleaseError(f"logged into account {account}, expected {env['AWS_ACCOUNT_ID']}")
    registry = f"{account}.dkr.ecr.{env['AWS_REGION']}.amazonaws.com"
    bucket = f"{project}-releases-{account}-{env['AWS_REGION']}"
    key = f"releases/{args.environment}/{args.version}.json"
    commit = run(["git", "rev-parse", "HEAD"]).stdout.strip()
    tag = f"{args.version}-{commit[:7]}"
    compatible = args.compatibility == "true"

    with tempfile.TemporaryDirectory(prefix="carta-release-") as temporary_dir:
        temporary = Path(temporary_dir)
        existing = aws(
            env,
            [
                "s3api",
                "head-object",
                "--bucket",
                bucket,
                "--key",
                key,
                "--query",
                "VersionId",
                "--output",
                "text",
            ],
            check=False,
        )
        if existing.returncode == 0:
            if not args.reuse_published:
                raise ReleaseError(f"{key} already exists; choose a new release version")
            version_id = existing.stdout.strip()
            published_path = temporary / "published.json"
            aws(
                env,
                [
                    "s3api",
                    "get-object",
                    "--bucket",
                    bucket,
                    "--key",
                    key,
                    "--version-id",
                    version_id,
                    str(published_path),
                ],
            )
            manifest = json.loads(published_path.read_text())
            validate_manifest(
                manifest,
                environment=args.environment,
                version=args.version,
                commit=commit,
                compatible=compatible,
                project=project,
                registry=registry,
            )
            validate_published_images(env, manifest, project)
            emit_outputs(manifest, version_id, tag, key)
            print(f"Reusing published manifest {key} (S3 version id: {version_id}); no images were rebuilt.")
            return
        if not object_absent_error(existing):
            raise ReleaseError(existing.stderr.strip())

        for repository in (f"{project}-frontend", f"{project}-backend"):
            result = aws(
                env,
                [
                    "ecr",
                    "describe-images",
                    "--repository-name",
                    repository,
                    "--image-ids",
                    f"imageTag={tag}",
                    "--query",
                    "imageDetails[0].imageDigest",
                    "--output",
                    "text",
                ],
                check=False,
            )
            found_tag = result.stdout.strip()
            if result.returncode == 0 and found_tag and found_tag != "None":
                raise ReleaseError(
                    f"partial publication detected: {repository}:{tag} exists but {key} does not"
                )

        password = aws(env, ["ecr", "get-login-password"]).stdout
        run(
            ["docker", "login", "--username", "AWS", "--password-stdin", registry],
            input_text=password,
        )
        frontend_image = f"{registry}/{project}-frontend:{tag}"
        backend_image = f"{registry}/{project}-backend:{tag}"
        test_image = f"{registry}/{project}-backend-test:{tag}"
        frontend_dir = Path(os.environ.get("FRONTEND_DIR", ROOT / "frontend"))
        backend_dir = Path(os.environ.get("BACKEND_DIR", ROOT / "backend"))
        run(
            [
                "docker",
                "build",
                "--platform",
                "linux/amd64",
                "-t",
                frontend_image,
                "--build-arg",
                f"NEXT_PUBLIC_API_URL={env['NEXT_PUBLIC_API_URL']}",
                "--build-arg",
                f"NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY={env['NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY']}",
                str(frontend_dir),
            ],
            capture=False,
        )
        run(
            [
                "docker",
                "build",
                "--platform",
                "linux/amd64",
                "-t",
                backend_image,
                str(backend_dir),
            ],
            capture=False,
        )
        run(
            [
                "docker",
                "build",
                "--platform",
                "linux/amd64",
                "--target",
                "test",
                "-t",
                test_image,
                str(backend_dir),
            ],
            capture=False,
        )

        run(["docker", "run", "--rm", test_image, "python", "-m", "pytest", "-q"], capture=False)
        heads = run(["docker", "run", "--rm", backend_image, "alembic", "heads"]).stdout.splitlines()
        if len([head for head in heads if head.strip()]) != 1:
            raise ReleaseError("multiple or missing Alembic heads")
        migration_revision = heads[0].split()[0]
        for image in (frontend_image, backend_image):
            run(["docker", "push", image], capture=False)
        frontend_digest = resolve_digest(env, f"{project}-frontend", tag)
        backend_digest = resolve_digest(env, f"{project}-backend", tag)

        config_archive = temporary / "config.tar.gz"
        build_config_archive(config_archive)
        config_sha = hashlib.sha256(config_archive.read_bytes()).hexdigest()
        config_version = config_sha[:12]
        config_key = f"releases/{args.environment}/config/{config_version}.tar.gz"
        put_once(bucket, config_key, config_archive, env)

        manifest = {
            "schemaVersion": 1,
            "release": args.version,
            "environment": args.environment,
            "sourceCommit": commit,
            "createdAt": f"{dt.datetime.now(dt.UTC):%Y-%m-%dT%H:%M:%SZ}",
            "images": {
                "frontend": {
                    "repository": f"{registry}/{project}-frontend",
                    "digest": frontend_digest,
                },
                "backend": {
                    "repository": f"{registry}/{project}-backend",
                    "digest": backend_digest,
                },
            },
            "deploymentConfig": {
                "version": config_version,
                "sha256": config_sha,
            },
            "migration": {
                "revision": migration_revision,
                "compatibleWithPrevious": compatible,
            },
        }
        validate_manifest(
            manifest,
            environment=args.environment,
            version=args.version,
            commit=commit,
            compatible=compatible,
            project=project,
            registry=registry,
        )
        manifest_path = temporary / "manifest.json"
        manifest_path.write_text(json.dumps(manifest, indent=2) + "\n")
        version_id = put_once(bucket, key, manifest_path, env)
        if version_id == "EXISTS":
            raise ReleaseError(f"{key} was created by someone else during publication")
        downloaded = temporary / "stored.json"
        aws(
            env,
            [
                "s3api",
                "get-object",
                "--bucket",
                bucket,
                "--key",
                key,
                "--version-id",
                version_id,
                str(downloaded),
            ],
        )
        if downloaded.read_bytes() != manifest_path.read_bytes():
            raise ReleaseError("stored manifest differs from the manifest that was published")
        emit_outputs(manifest, version_id, tag, key)
        print(f"Published {key} (S3 version id: {version_id})")
        print(f"Deploy with: deploy/scripts/run-deploy.sh {args.environment} {key} {version_id}")


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("environment")
    parser.add_argument("version")
    parser.add_argument("compatibility", nargs="?")
    parser.add_argument("--reuse-published", action="store_true")
    return parser.parse_args()


def main() -> int:
    try:
        publish(parse_args())
    except (ReleaseError, OSError, ValueError, json.JSONDecodeError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
