#!/bin/bash
# Usage: deploy/scripts/release.sh <dev|prod> <vX.Y.Z> <migration-compatible: true|false> [--reuse-published]
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
source deploy/scripts/lib.sh

ENVIRONMENT="${1:?dev|prod}"; VERSION="${2:?e.g. v1.0.0}"; COMPAT="${3:?migration-compatible must be explicitly true or false}"; shift 3
REUSE_PUBLISHED=0
for arg in "$@"; do
  [ "$arg" = "--reuse-published" ] || die "unknown release option: $arg"
  [ "$REUSE_PUBLISHED" -eq 0 ] || die "--reuse-published may only be supplied once"
  REUSE_PUBLISHED=1
done
[[ "$ENVIRONMENT" =~ ^(dev|prod)$ ]] || die "environment must be dev or prod"
[[ "$VERSION" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]] || die "version must look like v1.0.0"
[[ "$COMPAT" =~ ^(true|false)$ ]] || die "migration-compatible must be true or false"
[ -z "$(git status --porcelain)" ] || die "git working tree is not clean"

source "deploy/env/$ENVIRONMENT.public.env"
FRONTEND_DIR="${FRONTEND_DIR:-frontend}"; BACKEND_DIR="${BACKEND_DIR:-backend}"
[ -x deploy/config/deploy.sh ] || die "deploy/config/deploy.sh must be executable"

ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
[ "$ACCOUNT" = "$AWS_ACCOUNT_ID" ] || die "logged into account $ACCOUNT, expected $AWS_ACCOUNT_ID"
[ "${AWS_REGION:-}" = "${AWS_DEFAULT_REGION:-$AWS_REGION}" ] \
  || die "AWS_REGION and AWS_DEFAULT_REGION do not agree"
REG="${AWS_ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com"
REL="${PROJECT_NAME}-releases-${AWS_ACCOUNT_ID}-${AWS_REGION}"
KEY="releases/${ENVIRONMENT}/${VERSION}.json"
COMMIT=$(git rev-parse HEAD); TAG="${VERSION}-${COMMIT:0:7}"
TEST_IMAGE="$REG/${PROJECT_NAME}-backend-test:$TAG"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

write_output() {
  local name="$1" value="$2"
  [ -n "${GITHUB_OUTPUT:-}" ] || return 0
  [[ "$value" != *$'\n'* && "$value" != *$'\r'* ]] \
    || die "cannot emit multiline value for GitHub output $name"
  printf '%s=%s\n' "$name" "$value" >> "$GITHUB_OUTPUT"
}

emit_manifest_outputs() {
  local manifest="$1" version_id="$2" source_commit frontend_digest backend_digest
  source_commit=$(jq -er '.sourceCommit' "$manifest")
  frontend_digest=$(jq -er '.images.frontend.digest' "$manifest")
  backend_digest=$(jq -er '.images.backend.digest' "$manifest")
  write_output release "$VERSION"
  write_output source_commit "$source_commit"
  write_output manifest_key "$KEY"
  write_output manifest_version_id "$version_id"
  write_output frontend_digest "$frontend_digest"
  write_output backend_digest "$backend_digest"
  write_output image_tag "$TAG"
}

validate_published_manifest() {
  local manifest="$1" version_id="$2" source_commit
  jq -e --arg env "$ENVIRONMENT" --arg reg "$REG" --arg project "$PROJECT_NAME" \
    --arg rel "$VERSION" --arg commit "$COMMIT" --argjson compat "$COMPAT" \
    --arg fe_repo "$REG/${PROJECT_NAME}-frontend" --arg be_repo "$REG/${PROJECT_NAME}-backend" '
      .release == $rel and .environment == $env and .sourceCommit == $commit
      and .migration.compatibleWithPrevious == $compat
      and .images.frontend.repository == $fe_repo
      and .images.backend.repository == $be_repo
    ' "$manifest" >/dev/null || die "stored manifest does not match this release, environment, commit or compatibility decision"
  jq -e --arg env "$ENVIRONMENT" --arg reg "$REG" --arg project "$PROJECT_NAME" \
    -f deploy/config/manifest-check.jq "$manifest" >/dev/null \
    || die "stored manifest failed validation"
  [ -n "$version_id" ] && [ "$version_id" != "None" ] \
    || die "stored manifest has no S3 VersionId"
  for svc in frontend backend; do
    local repo repository digest found
    repo=$(jq -er ".images.$svc.repository" "$manifest")
    repository=${repo##*/}
    digest=$(jq -er ".images.$svc.digest" "$manifest")
    found=$(aws ecr describe-images --repository-name "$repository" --image-ids imageDigest="$digest" \
      --region "$AWS_REGION" --query 'imageDetails[0].imageDigest' --output text 2>/dev/null || true)
    [ "$found" = "$digest" ] \
      || die "stored manifest references an unavailable $svc image digest"
  done
}

EXISTING_VID=""
if EXISTING_VID=$(aws s3api head-object --bucket "$REL" --key "$KEY" \
  --query VersionId --output text 2>"$TMP/head-object.err"); then
  if [ "$REUSE_PUBLISHED" -ne 1 ]; then
    die "$KEY already exists; release versions are write-once. Choose a new version."
  fi
  aws s3api get-object --bucket "$REL" --key "$KEY" --version-id "$EXISTING_VID" \
    "$TMP/published.json" >/dev/null
  validate_published_manifest "$TMP/published.json" "$EXISTING_VID"
  emit_manifest_outputs "$TMP/published.json" "$EXISTING_VID"
  echo "Reusing published manifest $KEY (S3 version id: $EXISTING_VID); no images were rebuilt."
  exit 0
elif ! grep -Eq 'Not Found|404|NoSuchKey' "$TMP/head-object.err"; then
  die "could not check $KEY in S3: $(cat "$TMP/head-object.err")"
fi

for repository in "${PROJECT_NAME}-frontend" "${PROJECT_NAME}-backend"; do
  found_tag=$(aws ecr describe-images --repository-name "$repository" \
    --image-ids imageTag="$TAG" --region "$AWS_REGION" \
    --query 'imageDetails[0].imageDigest' --output text 2>/dev/null || true)
  [ -z "$found_tag" ] || [ "$found_tag" = "None" ] \
    || die "partial publication detected: image tag $repository:$TAG exists but $KEY does not. Create a fresh release version instead of retrying this tag."
done

echo "== build ($ENVIRONMENT, $TAG)"
aws ecr get-login-password --region "$AWS_REGION" | docker login --username AWS --password-stdin "$REG" >/dev/null
docker build --platform linux/amd64 -t "$REG/${PROJECT_NAME}-frontend:$TAG" \
  --build-arg NEXT_PUBLIC_API_URL="$NEXT_PUBLIC_API_URL" \
  --build-arg NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY="$NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY" "$FRONTEND_DIR"
docker build --platform linux/amd64 -t "$REG/${PROJECT_NAME}-backend:$TAG" "$BACKEND_DIR"
docker build --platform linux/amd64 --target test -t "$TEST_IMAGE" "$BACKEND_DIR"

echo "== checks"
bash deploy/scripts/checks.sh "$REG/${PROJECT_NAME}-backend:$TAG" "$TEST_IMAGE"
MIG_REV=$(docker run --rm "$REG/${PROJECT_NAME}-backend:$TAG" alembic heads | awk 'NR==1{print $1}')
[ -n "$MIG_REV" ] || die "could not read Alembic head"

echo "== push and resolve digests"
docker push "$REG/${PROJECT_NAME}-frontend:$TAG" >/dev/null
docker push "$REG/${PROJECT_NAME}-backend:$TAG" >/dev/null
digest_of() { aws ecr describe-images --repository-name "$1" --image-ids imageTag="$TAG" --region "$AWS_REGION" --query 'imageDetails[0].imageDigest' --output text; }
FE_DIGEST=$(digest_of "${PROJECT_NAME}-frontend"); BE_DIGEST=$(digest_of "${PROJECT_NAME}-backend")

echo "== deployment config bundle"
tar --sort=name --mtime='UTC 2020-01-01' --owner=0 --group=0 --numeric-owner -cf - -C deploy/config . | gzip -n > "$TMP/config.tar.gz"
CFG_SHA=$(sha256sum "$TMP/config.tar.gz" | cut -d' ' -f1); CFG_VER="${CFG_SHA:0:12}"
put_once "$REL" "releases/${ENVIRONMENT}/config/${CFG_VER}.tar.gz" "$TMP/config.tar.gz" >/dev/null

echo "== manifest"
jq -n --arg release "$VERSION" --arg env "$ENVIRONMENT" --arg commit "$COMMIT" --arg now "$(date -u +%FT%TZ)" \
  --arg fre "$REG/${PROJECT_NAME}-frontend" --arg fdg "$FE_DIGEST" --arg bre "$REG/${PROJECT_NAME}-backend" --arg bdg "$BE_DIGEST" \
  --arg cv "$CFG_VER" --arg cs "$CFG_SHA" --arg rev "$MIG_REV" --argjson compat "$COMPAT" '{
    schemaVersion: 1, release: $release, environment: $env, sourceCommit: $commit, createdAt: $now,
    images: { frontend: {repository: $fre, digest: $fdg}, backend: {repository: $bre, digest: $bdg} },
    deploymentConfig: { version: $cv, sha256: $cs },
    migration: { revision: $rev, compatibleWithPrevious: $compat }
  }' > "$TMP/manifest.json"
jq -e --arg env "$ENVIRONMENT" --arg reg "$REG" --arg project "$PROJECT_NAME" -f deploy/config/manifest-check.jq "$TMP/manifest.json" >/dev/null \
  || die "manifest failed validation"

VID=$(put_once "$REL" "$KEY" "$TMP/manifest.json")
[ "$VID" != "EXISTS" ] || die "$KEY was created by someone else a moment ago"
aws s3api get-object --bucket "$REL" --key "$KEY" --version-id "$VID" "$TMP/check.json" >/dev/null
cmp "$TMP/manifest.json" "$TMP/check.json" || die "stored manifest differs from what was written"

emit_manifest_outputs "$TMP/manifest.json" "$VID"

echo
echo "Published $KEY (S3 version id: $VID)"
echo "Deploy with:  deploy/scripts/run-deploy.sh $ENVIRONMENT $KEY $VID"