#!/usr/bin/env bash
set -euo pipefail

provider_arn="${1:?expected OIDC provider ARN}"
expected_sub="${2:?expected production subject}"
role_json=$(cat)

[[ "$expected_sub" != *'*'* ]] || {
  echo "ERROR: expected subject contains a wildcard" >&2
  exit 1
}

jq -e --arg fed "$provider_arn" --arg sub "$expected_sub" '
  .Role.AssumeRolePolicyDocument as $doc
  | ($doc.Statement | length) == 1
    and ($doc.Statement[0]
      | .Effect == "Allow"
        and .Action == "sts:AssumeRoleWithWebIdentity"
        and .Principal == {"Federated": $fed}
        and (.Condition | keys) == ["StringEquals"]
        and (.Condition.StringEquals | keys | sort) ==
            ["token.actions.githubusercontent.com:aud",
             "token.actions.githubusercontent.com:sub"]
        and .Condition.StringEquals["token.actions.githubusercontent.com:aud"] == "sts.amazonaws.com"
        and .Condition.StringEquals["token.actions.githubusercontent.com:sub"] == $sub)
' <<<"$role_json" >/dev/null
