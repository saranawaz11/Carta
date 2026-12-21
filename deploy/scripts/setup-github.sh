#!/usr/bin/env bash
# Configures the GitHub "production" environment, protections and non-secret
# variables for GitHub OIDC deployment. No AWS credentials are read, stored,
# printed or deleted by this script.
# Needs: gh (logged in with repository admin rights), jq.
set -euo pipefail
cd "$(dirname "$0")"
source ./prereqs.env
: "${GH_REPO:?}" "${AWS_REGION:?}" "${EXPECTED_ACCOUNT_ID:?}" "${ROLE_NAME:?}"

# The role ARN is not a secret. Derive it from the account and role name, or
# override with AWS_ROLE_ARN=<arn> in prereqs.env or the environment.
role_arn="${AWS_ROLE_ARN:-arn:aws:iam::$EXPECTED_ACCOUNT_ID:role/$ROLE_NAME}"
if [[ ! $role_arn =~ ^arn:aws:iam::([0-9]{12}):role/.+$ ]]; then
  echo "STOP: '$role_arn' is not a valid IAM role ARN." >&2
  exit 1
fi
if [[ ${BASH_REMATCH[1]} != "$EXPECTED_ACCOUNT_ID" ]]; then
  echo "STOP: role ARN account ${BASH_REMATCH[1]} does not match EXPECTED_ACCOUNT_ID $EXPECTED_ACCOUNT_ID." >&2
  exit 1
fi

# Reviewer defaults to you. Override with REVIEWER=<github-login>.
reviewer="${REVIEWER:-$(gh api user --jq .login)}"
reviewer_id=$(gh api "users/$reviewer" --jq .id)

echo "Repository: $GH_REPO  Reviewer: $reviewer"
echo "AWS account: $EXPECTED_ACCOUNT_ID  Region: $AWS_REGION"
echo "Production deploy role (assumed via GitHub OIDC): $role_arn"
echo "No AWS access keys are used or requested. The role and the OIDC provider are created manually in AWS."
read -rp "Type the repository name to continue: " confirm
[[ $confirm == "$GH_REPO" ]] || { echo "Aborted."; exit 1; }

# 1. Environment with required reviewer. prevent_self_review=false lets a solo
#    maintainer approve their own release; use true if you have a second reviewer.
#    can_admins_bypass=false stops repository admins from skipping the approval.
jq -n --argjson id "$reviewer_id" '{
  reviewers: [{type: "User", id: $id}],
  prevent_self_review: false,
  can_admins_bypass: false,
  deployment_branch_policy: {protected_branches: false, custom_branch_policies: true}
}' | gh api -X PUT "repos/$GH_REPO/environments/production" --input - >/dev/null

# 2. Verify the selected reviewer, admin-bypass setting and tag-policy mode.
environment=$(gh api "repos/$GH_REPO/environments/production")
if ! jq -e --argjson id "$reviewer_id" '
  .can_admins_bypass == false and
  .deployment_branch_policy.protected_branches == false and
  .deployment_branch_policy.custom_branch_policies == true and
  ([.protection_rules[]? | select(.type == "required_reviewers") |
    select(.prevent_self_review == false) |
    select((.reviewers | length) == 1) |
    select(any(.reviewers[]?; .type == "User" and .reviewer.id == $id))] | length) == 1
' <<<"$environment" >/dev/null; then
  echo "STOP: required reviewer, admin-bypass or deployment policy was not configured as requested." >&2
  echo "No variables were stored." >&2
  exit 1
fi

# 3. Only version tags may deploy to production.
policies="repos/$GH_REPO/environments/production/deployment-branch-policies"
existing=$(gh api --paginate "$policies?per_page=100" | jq -s '.')
if ! jq -e 'all(.[].branch_policies[]; .name == "v*.*.*" and .type == "tag")' <<<"$existing" >/dev/null; then
  echo "STOP: existing production deployment policies allow other refs; review them in GitHub settings." >&2
  exit 1
fi
if ! jq -e 'any(.[].branch_policies[]; .name == "v*.*.*" and .type == "tag")' <<<"$existing" >/dev/null; then
  gh api -X POST "$policies" -f name='v*.*.*' -f type=tag >/dev/null
fi
existing=$(gh api --paginate "$policies?per_page=100" | jq -s '.')
if ! jq -e '[.[].branch_policies[]] | length == 1 and .[0].name == "v*.*.*" and .[0].type == "tag"' <<<"$existing" >/dev/null; then
  echo "STOP: production tag policy could not be verified." >&2
  exit 1
fi

# 4. Rulesets: protect main and make release tags immovable.
ruleset() { # name, json
  if gh api "repos/$GH_REPO/rulesets" --jq '.[].name' | grep -qxF "$1"; then
    echo "Ruleset '$1' exists; review it in Settings > Rules."
  else
    gh api -X POST "repos/$GH_REPO/rulesets" --input - <<<"$2" >/dev/null
    echo "Created ruleset '$1'."
  fi
}

ruleset protect-main '{
  "name": "protect-main", "target": "branch", "enforcement": "active",
  "conditions": {"ref_name": {"include": ["refs/heads/main"], "exclude": []}},
  "rules": [
    {"type": "deletion"},
    {"type": "non_fast_forward"},
    {"type": "pull_request", "parameters": {
      "required_approving_review_count": 0,
      "dismiss_stale_reviews_on_push": false,
      "require_code_owner_review": false,
      "require_last_push_approval": false,
      "required_review_thread_resolution": false}}
  ]
}'

ruleset release-tags '{
  "name": "release-tags", "target": "tag", "enforcement": "active",
  "conditions": {"ref_name": {"include": ["refs/tags/v*"], "exclude": []}},
  "rules": [{"type": "deletion"}, {"type": "update"}]
}'

# 5. Non-secret environment variables. These are variables, not secrets: the
#    role ARN, region and account ID are identifiers, not credentials.
gh variable set AWS_ROLE_ARN   --env production --repo "$GH_REPO" --body "$role_arn"
gh variable set AWS_REGION     --env production --repo "$GH_REPO" --body "$AWS_REGION"
gh variable set AWS_ACCOUNT_ID --env production --repo "$GH_REPO" --body "$EXPECTED_ACCOUNT_ID"

# 6. Report (names only) any legacy AWS secrets. They are NOT touched here.
#    They are removed later, only after the OIDC path is proven and other
#    consumers of the CI user have been checked.
secrets=$(gh secret list --env production --repo "$GH_REPO" --json name)
if jq -e 'any(.[]; .name | test("^AWS_(ACCESS_KEY_ID|SECRET_ACCESS_KEY|SESSION_TOKEN)$"))' <<<"$secrets" >/dev/null; then
  echo "NOTE: legacy AWS key secrets still exist in the production environment:"
  jq -r '.[] | select(.name | test("^AWS_(ACCESS_KEY_ID|SECRET_ACCESS_KEY|SESSION_TOKEN)$")) | "  - " + .name' <<<"$secrets"
  echo "They were left in place as a rollback path. Do not delete them until OIDC deployment is proven."
fi

echo "Done. Production environment variables:"
gh variable list --env production --repo "$GH_REPO"
echo "No credentials were read, printed or deleted."