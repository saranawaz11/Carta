die() { echo "ERROR: $*" >&2; exit 1; }

# put_once <bucket> <key> <file>  -> prints the S3 VersionId, or EXISTS if the key was already there
put_once() {
  local out
  if out=$(aws s3api put-object --bucket "$1" --key "$2" --body "$3" --if-none-match '*' \
            --query VersionId --output text 2>&1); then
    echo "$out"
  elif grep -q "PreconditionFailed" <<<"$out"; then
    echo "EXISTS"
  else
    die "$out"
  fi
}

# find_instance <env> -> instance id of the one running carta-<env> host
find_instance() {
  local ids
  ids=$(aws ec2 describe-instances \
    --filters "Name=tag:Name,Values=carta-studio-$1" "Name=tag:ManagedBy,Values=terraform" "Name=instance-state-name,Values=running" \
    --query "Reservations[].Instances[].InstanceId" --output text)
  [ "$(wc -w <<<"$ids")" -eq 1 ] || die "expected exactly one running carta-$1 instance, found: ${ids:-none}"
  echo "$ids"
}

# ssm_run <instance-id> <command, no double quotes>  -> prints output, succeeds only on Success
ssm_run() {
  local id="$1" cmd="$2" cid status="Pending"
  cid=$(aws ssm send-command --instance-ids "$id" --document-name AWS-RunShellScript \
        --comment "carta" --parameters "commands=[\"$cmd\"]" --query Command.CommandId --output text)
  for _ in $(seq 1 240); do
    sleep 5
    status=$(aws ssm get-command-invocation --command-id "$cid" --instance-id "$id" --query Status --output text 2>/dev/null || echo Pending)
    case "$status" in Success|Failed|TimedOut|Cancelled) break ;; esac
  done
  aws ssm get-command-invocation --command-id "$cid" --instance-id "$id" --query StandardOutputContent --output text
  aws ssm get-command-invocation --command-id "$cid" --instance-id "$id" --query StandardErrorContent --output text >&2
  echo "SSM status: $status"
  [ "$status" = "Success" ]
}