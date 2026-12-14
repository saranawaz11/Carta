#!/bin/bash
# Public health checks for one environment (no AWS login needed).
# Usage: deploy/scripts/smoke-test.sh <dev|prod> [expected-public-ip]
set -uo pipefail
cd "$(git rev-parse --show-toplevel)"
ENVIRONMENT="${1:?dev|prod}"; EXPECTED_IP="${2:-}"
source "deploy/env/$ENVIRONMENT.public.env"
HOST="$PUBLIC_HOSTNAME"
FAILS=0
ok()  { echo "PASS  $*"; }
bad() { echo "FAIL  $*"; FAILS=$((FAILS + 1)); }

# ---- DNS
IP=$(dig +short "$HOST" @8.8.8.8 | tail -n1)
[ -n "$IP" ] && ok "public DNS: $HOST -> $IP" || bad "public DNS has no answer for $HOST"
if [ -n "$EXPECTED_IP" ]; then
  [ "$IP" = "$EXPECTED_IP" ] && ok "DNS matches expected IP" || bad "DNS answer $IP != expected $EXPECTED_IP"
fi
ZONE_NS=$(dig +short NS cartastudio.me @8.8.8.8 | head -n1)
grep -q awsdns <<<"$ZONE_NS" && ok "delegated to Route 53 ($ZONE_NS)" || bad "domain is not delegated to Route 53"
AUTH_IP=$(dig +short "$HOST" @"$ZONE_NS" | tail -n1)
[ -n "$AUTH_IP" ] && [ "$AUTH_IP" = "$IP" ] && ok "authoritative answer equals public answer" || bad "authoritative '$AUTH_IP' != public '$IP'"

# ---- TLS
TLS=$(echo | openssl s_client -connect "$HOST:443" -servername "$HOST" -verify_hostname "$HOST" -verify_return_error 2>&1)
grep -q "Verify return code: 0" <<<"$TLS" && ok "TLS chain and hostname verify" || bad "TLS verification failed"
CERT=$(echo | openssl s_client -connect "$HOST:443" -servername "$HOST" 2>/dev/null | openssl x509 2>/dev/null)
ISSUER=$(openssl x509 -noout -issuer <<<"$CERT" 2>/dev/null)
if grep -q "Let's Encrypt" <<<"$ISSUER" && ! grep -qi staging <<<"$ISSUER"; then ok "issuer: $ISSUER"; else bad "unexpected issuer: $ISSUER"; fi
openssl x509 -noout -checkend $((14 * 86400)) <<<"$CERT" >/dev/null 2>&1 && ok "certificate valid 14+ more days" || bad "certificate expires within 14 days"
openssl x509 -noout -ext subjectAltName <<<"$CERT" 2>/dev/null | grep -q "DNS:$HOST" && ok "certificate names $HOST" || bad "certificate does not name $HOST"

# ---- HTTP behaviour
R=$(curl -s -m 15 -o /dev/null -w '%{http_code} %{redirect_url}' "http://$HOST/")
[ "$R" = "301 https://$HOST/" ] && ok "HTTP redirects to HTTPS" || bad "HTTP redirect wrong: '$R'"
A=$(curl -s -m 15 -o /dev/null -w '%{http_code}' "http://$HOST/.well-known/acme-challenge/smoke-test")
[ "$A" = "404" ] && ok "ACME path served by proxy, not redirected" || bad "ACME path returned $A (expected 404)"
curl -fsS -m 15 "https://$HOST/" -o /dev/null 2>/dev/null && ok "frontend responds over HTTPS" || bad "frontend did not respond"
READY=$(curl -fsS -m 15 "https://$HOST/api/ready" 2>/dev/null)
grep -qi ready <<<"$READY" && ok "API /ready: $READY" || bad "API /ready failed"

# ---- ports that must stay closed
for p in 22 3000 8000 6379; do
  if nc -z -w3 "$IP" "$p" 2>/dev/null; then bad "port $p is reachable"; else ok "port $p closed"; fi
done

echo
[ "$FAILS" -eq 0 ] && echo "ALL CHECKS PASSED ($ENVIRONMENT)" || { echo "$FAILS CHECK(S) FAILED ($ENVIRONMENT)"; exit 1; }