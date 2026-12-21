#!/usr/bin/env bash
# Read-only AWS and DNS/TLS checks. Run locally with an operator profile:
#   AWS_PROFILE=<operator> deploy/scripts/check-prereqs.sh
# The operator login is only used to run these checks. It is separate from the
# GitHub OIDC deploy role that the checks inspect.
# Never prints credentials or secret values.
set -uo pipefail
cd "$(dirname "$0")"
source ./prereqs.env || exit 1
for cmd in aws jq curl; do
  command -v "$cmd" >/dev/null || { echo "Missing required command: $cmd" >&2; exit 1; }
done
if ! command -v dig >/dev/null && ! command -v nslookup >/dev/null; then
  echo "Missing required DNS command: install dig or make nslookup available" >&2
  exit 1
fi
for v in AWS_REGION EXPECTED_ACCOUNT_ID ROLE_NAME EXPECTED_SUB INSTANCE_TAG_KEY \
  INSTANCE_TAG_VALUE ECR_REPOS MANIFEST_BUCKET SECRET_IDS APP_DOMAIN; do
  [[ -n ${!v:-} ]] || { echo "Missing $v in prereqs.env" >&2; exit 1; }
done
export AWS_REGION AWS_DEFAULT_REGION="$AWS_REGION" AWS_PAGER=""

resolve_a() {
  local host="$1"
  if command -v dig >/dev/null; then
    dig +short "$host" A | tail -n1
  else
    nslookup -type=A "$host" 2>/dev/null \
      | awk '/^Address: / {sub(/\r$/, "", $2); address=$2} END {print address}'
  fi
}

fails=0
pass() { echo "PASS  $*"; }
fail() { echo "FAIL  $*"; fails=$((fails + 1)); }

account=$(aws sts get-caller-identity --query Account --output text)
[[ $account == "$EXPECTED_ACCOUNT_ID" ]] && pass "AWS account $account" \
  || { fail "wrong or unknown account: '$account'"; exit 1; }

echo "== Instance and SSM =="
if instance_ids=$(aws ec2 describe-instances \
  --filters "Name=tag:$INSTANCE_TAG_KEY,Values=$INSTANCE_TAG_VALUE" \
            "Name=tag:ManagedBy,Values=terraform" \
            "Name=instance-state-name,Values=running" \
  --query 'Reservations[].Instances[].InstanceId' --output text); then
  read -r -a ids <<<"$(tr '\n' ' ' <<<"$instance_ids")"
else
  echo "FAIL  could not discover instances" >&2
  exit 1
fi
instance=""
if [[ ${#ids[@]} == 1 ]]; then
  instance=${ids[0]}; pass "one running host: $instance"
  ping=$(aws ssm describe-instance-information \
    --filters "Key=InstanceIds,Values=$instance" \
    --query 'InstanceInformationList[0].PingStatus' --output text)
  [[ $ping == Online ]] && pass "SSM online" || fail "SSM status: $ping"
else
  fail "expected exactly one running host, found ${#ids[@]}"
fi

echo "== ECR, S3, Secrets Manager =="
for repo in $ECR_REPOS; do
  m=$(aws ecr describe-repositories --repository-names "$repo" \
    --query 'repositories[0].imageTagMutability' --output text 2>/dev/null)
  [[ $m == IMMUTABLE ]] && pass "ECR $repo immutable" || fail "ECR $repo: ${m:-not found}"
done
ver=$(aws s3api get-bucket-versioning --bucket "$MANIFEST_BUCKET" --query Status --output text)
[[ $ver == Enabled ]] && pass "S3 versioning" || fail "S3 versioning: ${ver:-unreadable}"
for s in $SECRET_IDS; do
  stages=$(aws secretsmanager list-secret-version-ids --secret-id "$s" \
    --query 'Versions[].VersionStages[]' --output text 2>/dev/null)
  [[ $stages == *AWSCURRENT* ]] && pass "secret $s has a current version" \
    || fail "secret $s: no current version"
done

echo "== GitHub OIDC provider =="
provider_arn="arn:aws:iam::$account:oidc-provider/token.actions.githubusercontent.com"
if provider=$(aws iam get-open-id-connect-provider \
  --open-id-connect-provider-arn "$provider_arn" --output json 2>/dev/null); then
  pass "OIDC provider exists: token.actions.githubusercontent.com"
  if jq -e '.ClientIDList | index("sts.amazonaws.com")' <<<"$provider" >/dev/null; then
    pass "OIDC provider accepts audience sts.amazonaws.com"
  else
    fail "OIDC provider does not list sts.amazonaws.com in ClientIDList"
  fi
else
  fail "GitHub OIDC provider missing or unreadable: $provider_arn"
fi

echo "== Deploy role trust =="
role_arn=""
if ! role_json=$(aws iam get-role --role-name "$ROLE_NAME" --output json 2>/dev/null); then
  fail "could not read IAM role '$ROLE_NAME' (missing, or no iam:GetRole permission)"
  exit 1
fi
role_arn=$(jq -r '.Role.Arn' <<<"$role_json")
pass "role exists: $role_arn"

if bash ./validate-role-trust.sh "$provider_arn" "$EXPECTED_SUB" <<<"$role_json" >/dev/null 2>&1; then
  pass "role trust: only the GitHub provider, aud=sts.amazonaws.com, exact sub=$EXPECTED_SUB"
else
  fail "role trust does not exactly match the expected provider, audience and subject"
fi

echo "== Deploy role permissions (simulation) =="
sim() { # action, resource
  local action="$1" resource="$2"
  shift 2
  # IAM also reports the SSM tag condition as missing for unrelated denied actions.
  if [[ $# -eq 0 ]]; then
    set -- --context-entries "ContextKeyName=ssm:resourceTag/Environment,ContextKeyValues=prod,ContextKeyType=string"
  fi
  aws iam simulate-principal-policy --policy-source-arn "$role_arn" \
    --action-names "$action" --resource-arns "$resource" "$@" --output json |
    jq -er '.EvaluationResults[0] |
      select((.MissingContextValues // [] | length) == 0) |
      .EvalDecision | select(. == "allowed" or . == "explicitDeny" or . == "implicitDeny")'
}
need() {
  local d
  if ! d=$(sim "$@"); then
    fail "could not simulate $1 on $2 (error or missing context)"
  elif [[ $d == allowed ]]; then pass "$1"
  else fail "$1 on $2: $d"; fi
}
deny() {
  local d
  if ! d=$(sim "$@"); then
    fail "could not simulate $1 on $2 (error or missing context)"
  elif [[ $d == explicitDeny || $d == implicitDeny ]]; then pass "not allowed: $1"
  else fail "excess permission: $1"; fi
}
echo "NOTE  IAM simulation is advisory. It does not establish access under resource policies or actual request conditions."

arn="arn:aws"
need ecr:GetAuthorizationToken '*'
for repo in $ECR_REPOS; do
  r="$arn:ecr:$AWS_REGION:$account:repository/$repo"
  for a in BatchCheckLayerAvailability InitiateLayerUpload UploadLayerPart \
    CompleteLayerUpload PutImage BatchGetImage GetDownloadUrlForLayer DescribeImages; do
    need "ecr:$a" "$r"
  done
  deny ecr:DeleteRepository "$r"
  deny ecr:BatchDeleteImage "$r"
done
obj="$arn:s3:::$MANIFEST_BUCKET/${MANIFEST_PREFIX:-}prereq-check"
for a in PutObject GetObject GetObjectVersion; do need "s3:$a" "$obj"; done
need s3:ListBucket "$arn:s3:::$MANIFEST_BUCKET"
deny s3:DeleteObject "$obj"
deny s3:DeleteObjectVersion "$obj"
need ec2:DescribeInstances '*'
if [[ -n $instance ]]; then
  need ssm:SendCommand "$arn:ssm:$AWS_REGION::document/AWS-RunShellScript"
  env_tag=$(aws ec2 describe-instances --instance-ids "$instance" \
    --query "Reservations[0].Instances[0].Tags[?Key=='Environment'].Value | [0]" --output text)
  if [[ -n $env_tag && $env_tag != None ]]; then
    need ssm:SendCommand "$arn:ec2:$AWS_REGION:$account:instance/$instance" \
      --context-entries "ContextKeyName=ssm:resourceTag/Environment,ContextKeyValues=$env_tag,ContextKeyType=string"
  else
    fail "could not read host Environment tag for SSM simulation"
  fi
fi
need ssm:GetCommandInvocation '*'
deny iam:CreateAccessKey "$arn:iam::$account:user/*"
deny ec2:TerminateInstances '*'
for s in $SECRET_IDS; do
  s_arn=$(aws secretsmanager describe-secret --secret-id "$s" --query ARN --output text 2>/dev/null)
  if [[ -n $s_arn && $s_arn != None ]]; then
    deny secretsmanager:GetSecretValue "$s_arn"
  else
    fail "could not read secret metadata for $s"
  fi
done

echo "== DNS and TLS =="
ip=$(resolve_a "$APP_DOMAIN")
[[ -n $ip ]] && pass "DNS resolves to $ip" || fail "DNS does not resolve"
if [[ -n $instance ]]; then
  host_ip=$(aws ec2 describe-instances --instance-ids "$instance" \
    --query 'Reservations[0].Instances[0].PublicIpAddress' --output text)
  [[ $ip == "$host_ip" ]] && pass "DNS points to the host" \
    || echo "CHECK DNS is $ip, host is $host_ip (fine only if a proxy/LB is intended)"
fi
code=$(curl -fsS -o /dev/null -w '%{http_code}' --max-time 15 "https://$APP_DOMAIN/")
[[ $? == 0 ]] && pass "TLS and frontend response (HTTP $code)" || fail "TLS/frontend HTTPS connection (HTTP $code)"
code=$(curl -fsS -o /dev/null -w '%{http_code}' --max-time 15 "https://$APP_DOMAIN/api/ready")
[[ $? == 0 && $code == 200 ]] && pass "public API readiness" || fail "public API readiness (HTTP $code)"

echo "CHECK Host launcher/config, Redis mount, and signed-in Clerk/browser flows require manual verification."

echo; echo "Automated check failures: $fails (manual checks remain)"
(( fails == 0 ))