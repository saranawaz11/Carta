#!/usr/bin/env bash
set -euo pipefail

root=$(git rev-parse --show-toplevel)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
provider="arn:aws:iam::912243546242:oidc-provider/token.actions.githubusercontent.com"
subject="repo:saranawaz11/Carta:environment:production"

valid_role() {
  jq -n --arg provider "$provider" --arg subject "$subject" '{
    Role: {AssumeRolePolicyDocument: {
      Statement: [{
        Effect: "Allow",
        Action: "sts:AssumeRoleWithWebIdentity",
        Principal: {Federated: $provider},
        Condition: {StringEquals: {
          "token.actions.githubusercontent.com:aud": "sts.amazonaws.com",
          "token.actions.githubusercontent.com:sub": $subject
        }}
      }]
    }}
  }'
}

valid_role | bash "$root/deploy/scripts/validate-role-trust.sh" "$provider" "$subject"
if jq -n --arg provider "$provider" --arg subject "$subject" '{
  Role: {AssumeRolePolicyDocument: {Statement: [{
    Effect: "Allow", Action: "sts:AssumeRoleWithWebIdentity",
    Principal: {Federated: $provider},
    Condition: {StringEquals: {
      "token.actions.githubusercontent.com:aud": "wrong",
      "token.actions.githubusercontent.com:sub": $subject
    }}
  }]}}
}' | bash "$root/deploy/scripts/validate-role-trust.sh" "$provider" "$subject" 2>/dev/null; then
  echo "Role trust with wrong audience was accepted" >&2
  exit 1
fi
if valid_role | bash "$root/deploy/scripts/validate-role-trust.sh" \
  "$provider" 'repo:saranawaz11/*:environment:production' 2>/dev/null; then
  echo "Wildcard subject was accepted" >&2
  exit 1
fi

if bash "$root/deploy/scripts/release.sh" prod v1.2.3 2>"$tmp/release.err"; then
  echo "Missing migration attestation was accepted" >&2
  exit 1
fi
if GITHUB_ACTIONS=false bash "$root/deploy/scripts/run-deploy.sh" prod \
  releases/prod/v1.2.3.json version-123 --automation \
  2>"$tmp/automation.err"; then
  echo "Automation without release identity was accepted" >&2
  exit 1
fi
if printf 'not approved\n' | bash "$root/deploy/scripts/run-deploy.sh" prod \
  releases/prod/v1.2.3.json version-123 2>"$tmp/manual.err"; then
  echo "Interactive production protection was bypassed" >&2
  exit 1
fi

grep -q 'migration-compatible must be explicitly true or false' "$tmp/release.err"
grep -q 'only available in GitHub Actions' "$tmp/automation.err"
grep -q 'not approved' "$tmp/manual.err"
grep -q 'write_output("source_commit"' "$root/deploy/operations/release.py"
grep -q 'write_output("manifest_key"' "$root/deploy/operations/release.py"
grep -q 'write_output("manifest_version_id"' "$root/deploy/operations/release.py"
grep -q 'write_output("frontend_digest"' "$root/deploy/operations/release.py"
grep -q 'write_output("backend_digest"' "$root/deploy/operations/release.py"
grep -q 'cancel-in-progress: false' "$root/.github/workflows/production-release.yml"
grep -q 'migration-compatible: true' "$root/.github/workflows/production-release.yml"
grep -q -- '--reuse-published' "$root/.github/workflows/production-release.yml"
grep -q -- '--expected-commit' "$root/.github/workflows/production-release.yml"
grep -q 'id-token: write' "$root/.github/workflows/production-release.yml"
grep -q 'environment: production' "$root/.github/workflows/oidc-preflight.yml"
grep -q 'Read-only OIDC preflight passed' "$root/.github/workflows/oidc-preflight.yml"
[[ $(git -C "$root" ls-files --stage deploy/config/deploy.sh) == 100755\ * ]] \
  || { echo "Compatibility deploy/config/deploy.sh is not executable in Git" >&2; exit 1; }
[ -x "$root/deploy/config/deploy.py" ] \
  || { echo "Bundled deploy/config/deploy.py is not executable" >&2; exit 1; }

awk '
  { sub(/\r$/, "") }
  /id: release$/ { step = 1 }
  step && /run: \|$/ { script = 1; next }
  script && /^      - / { exit }
  script { sub(/^          /, ""); print }
' "$root/.github/workflows/production-release.yml" > "$tmp/verify-release.sh"
mkdir "$tmp/repo" "$tmp/bin"
git -C "$tmp/repo" init -q
git -C "$tmp/repo" -c user.name=test -c user.email=test@example.com commit --allow-empty -qm initial
git -C "$tmp/repo" tag v1.2.3
git -C "$tmp/repo" update-ref refs/remotes/origin/main HEAD
cat > "$tmp/bin/gh" <<'EOF'
#!/usr/bin/env bash
set -e
[[ "$*" == "api repos/example/repo/releases/123" ]]
cat "$RELEASE_FIXTURE"
EOF
chmod +x "$tmp/bin/gh"
jq -n '{action:"published", release:{id:123, tag_name:"v1.2.3", draft:false, prerelease:false, body:""}}' > "$tmp/event.json"
jq -n '{id:123, tag_name:"v1.2.3", draft:false, prerelease:false, body:"migration-compatible: true"}' > "$tmp/release.json"
verify_release() {
  (cd "$tmp/repo" && PATH="$tmp/bin:$PATH" EVENT_PATH="$tmp/event.json" \
    GITHUB_REPOSITORY=example/repo RELEASE_FIXTURE="$tmp/release.json" \
    GITHUB_OUTPUT="$tmp/output" bash "$tmp/verify-release.sh")
}
verify_release
grep -q '^tag=v1.2.3$' "$tmp/output"
grep -q "^commit=$(git -C "$tmp/repo" rev-parse HEAD)$" "$tmp/output"
for mutation in \
  '.body = ""' \
  '.body = "migration-compatible: false"' \
  '.body = "migration-compatible: true\nmigration-compatible: true"' \
  '.tag_name = "v9.9.9"' \
  '.draft = true' \
  '.prerelease = true' \
  '.id = 124'; do
  jq "$mutation" "$tmp/release.json" > "$tmp/invalid.json"
  mv "$tmp/invalid.json" "$tmp/release.json"
  if verify_release 2>/dev/null; then
    echo "Invalid current release accepted: $mutation" >&2
    exit 1
  fi
  jq -n '{id:123, tag_name:"v1.2.3", draft:false, prerelease:false, body:"migration-compatible: true"}' > "$tmp/release.json"
done
if grep -Eq 'ssm send-command|release\.sh|run-deploy\.sh' "$root/.github/workflows/oidc-preflight.yml"; then
  echo "OIDC preflight contains a publication or deployment command" >&2
  exit 1
fi

set +e
ssm_output=$({
  aws() {
    if [[ $1 == ssm && $2 == send-command ]]; then
      echo command-failed
    elif [[ $1 == ssm && $2 == get-command-invocation && $* == *Status* ]]; then
      echo Failed
    elif [[ $1 == ssm && $2 == get-command-invocation && $* == *StandardOutputContent* ]]; then
      echo output-before-failure
    elif [[ $1 == ssm && $2 == get-command-invocation && $* == *StandardErrorContent* ]]; then
      echo host-script-failed >&2
    else
      return 90
    fi
  }
  sleep() { :; }
  source "$root/deploy/scripts/lib.sh"
  ssm_run i-123 "echo test"
} 2>&1)
ssm_status=$?
set -e
if [[ $ssm_status -eq 0 ]] || [[ $ssm_output != *"SSM status: Failed"* ]] \
  || [[ $ssm_output != *host-script-failed* ]]; then
  echo "SSM failure did not propagate with output: $ssm_output" >&2
  exit 1
fi

echo "Release safety checks passed"
