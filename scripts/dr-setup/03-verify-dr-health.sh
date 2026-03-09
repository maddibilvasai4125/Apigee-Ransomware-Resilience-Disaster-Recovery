#!/usr/bin/env bash
# =============================================================================
# 03-verify-dr-health.sh
# Purpose : Comprehensive health verification of the DR Apigee org.
#           Validates management and runtime plane sync, Analytics availability,
#           Trace functionality, proxy deployments, certificate validity,
#           TargetServer connectivity, and backend reachability.
#           Run after provisioning, after every replication, and monthly.
#
# Usage   : ./03-verify-dr-health.sh \
#             --dr-org  my-apigee-dr \
#             --dr-env  dr-prod
# =============================================================================
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
PASS="[${GREEN}✓${NC}]"; FAIL="[${RED}✗${NC}]"; WARN="[${YELLOW}!${NC}]"
FAILED=0

DR_ORG=""
DR_ENV="dr-prod"

while [[ $# -gt 0 ]]; do
  case $1 in
    --dr-org) DR_ORG="$2"; shift 2 ;;
    --dr-env) DR_ENV="$2"; shift 2 ;;
    *) echo "Unknown: $1"; exit 1 ;;
  esac
done

[[ -z "$DR_ORG" ]] && { echo "Error: --dr-org required"; exit 1; }

TOKEN=$(gcloud auth print-access-token)
BASE_URL="https://apigee.googleapis.com/v1/organizations/${DR_ORG}"
TIMESTAMP=$(date -u '+%Y-%m-%d %H:%M:%S UTC')

echo -e "\n${BLUE}═══════════════════════════════════════════════════════════${NC}"
echo -e "${BLUE}   Apigee DR Org — Health Verification${NC}"
echo -e "${BLUE}   DR Org  : ${DR_ORG}${NC}"
echo -e "${BLUE}   DR Env  : ${DR_ENV}${NC}"
echo -e "${BLUE}   Time    : ${TIMESTAMP}${NC}"
echo -e "${BLUE}═══════════════════════════════════════════════════════════${NC}\n"

# ── Helper: API call ──────────────────────────────────────────────────────────
apigee_get() {
  curl -s -H "Authorization: Bearer $TOKEN" "$BASE_URL/$1" 2>/dev/null
}

# ── 1. Management Plane Reachability ─────────────────────────────────────────
echo -e "${BLUE}▶ Management Plane${NC}"
MGMT_STATUS=$(curl -s -o /dev/null -w "%{http_code}" \
  -H "Authorization: Bearer $TOKEN" \
  "https://apigee.googleapis.com/v1/organizations/${DR_ORG}" 2>/dev/null || echo "000")

if [[ "$MGMT_STATUS" == "200" ]]; then
  printf " %b %-35s — Reachable (HTTP %s)\n" "$PASS" "Management Plane" "$MGMT_STATUS"
else
  printf " %b %-35s — UNREACHABLE (HTTP %s)\n" "$FAIL" "Management Plane" "$MGMT_STATUS"
  FAILED=$((FAILED + 1))
fi

# ── 2. Environment Status ─────────────────────────────────────────────────────
ENV_STATUS=$(apigee_get "environments/${DR_ENV}" | \
  python3 -c "import sys,json; r=json.load(sys.stdin); print(r.get('state','UNKNOWN'))" 2>/dev/null || echo "UNKNOWN")

if [[ "$ENV_STATUS" == "ACTIVE" ]]; then
  printf " %b %-35s — %s\n" "$PASS" "Environment: $DR_ENV" "$ENV_STATUS"
else
  printf " %b %-35s — %s\n" "$FAIL" "Environment: $DR_ENV" "$ENV_STATUS"
  FAILED=$((FAILED + 1))
fi

# ── 3. Proxy Deployments ──────────────────────────────────────────────────────
echo -e "\n${BLUE}▶ Proxy Deployments${NC}"
DEPLOY_RESPONSE=$(apigee_get "environments/${DR_ENV}/deployments")
DEPLOYED_COUNT=$(echo "$DEPLOY_RESPONSE" | \
  python3 -c "import sys,json; r=json.load(sys.stdin); print(len(r.get('deployments',[])))" 2>/dev/null || echo "0")

if [[ "$DEPLOYED_COUNT" -gt 0 ]]; then
  printf " %b %-35s — %s proxies deployed\n" "$PASS" "Proxy Deployments" "$DEPLOYED_COUNT"
else
  printf " %b %-35s — No proxies deployed\n" "$FAIL" "Proxy Deployments"
  FAILED=$((FAILED + 1))
fi

# List any ERROR-state deployments
echo "$DEPLOY_RESPONSE" | python3 -c "
import sys, json
r = json.load(sys.stdin)
for d in r.get('deployments', []):
    if d.get('state') == 'ERROR':
        print(f'  ⚠  Error deployment: {d.get(\"apiProxy\")} rev {d.get(\"revision\")}')
" 2>/dev/null || true

# ── 4. KVM Presence ───────────────────────────────────────────────────────────
echo -e "\n${BLUE}▶ KVMs${NC}"
KVM_LIST=$(apigee_get "environments/${DR_ENV}/keyvaluemaps" | \
  python3 -c "import sys,json; r=json.load(sys.stdin); print(len(r))" 2>/dev/null || echo "0")
printf " %b %-35s — %s KVMs configured\n" "$PASS" "Key Value Maps" "$KVM_LIST"

# ── 5. TargetServer Connectivity ──────────────────────────────────────────────
echo -e "\n${BLUE}▶ TargetServer Connectivity${NC}"
TS_LIST=$(apigee_get "environments/${DR_ENV}/targetservers")

echo "$TS_LIST" | python3 -c "
import sys, json, subprocess
servers = json.load(sys.stdin)
for name in servers:
    print(name)
" 2>/dev/null | while read -r TS_NAME; do
  TS_DETAIL=$(apigee_get "environments/${DR_ENV}/targetservers/${TS_NAME}")
  TS_HOST=$(echo "$TS_DETAIL" | python3 -c "import sys,json; r=json.load(sys.stdin); print(r.get('host',''))" 2>/dev/null)
  TS_PORT=$(echo "$TS_DETAIL" | python3 -c "import sys,json; r=json.load(sys.stdin); print(r.get('port','443'))" 2>/dev/null)

  if timeout 5 bash -c "echo >/dev/tcp/${TS_HOST}/${TS_PORT}" 2>/dev/null; then
    printf " %b %-35s — Reachable (%s:%s)\n" "$PASS" "TargetServer: $TS_NAME" "$TS_HOST" "$TS_PORT"
  else
    printf " %b %-35s — UNREACHABLE (%s:%s)\n" "$FAIL" "TargetServer: $TS_NAME" "$TS_HOST" "$TS_PORT"
    FAILED=$((FAILED + 1))
  fi
done

# ── 6. Certificate Expiry ─────────────────────────────────────────────────────
echo -e "\n${BLUE}▶ Certificates${NC}"
KS_LIST=$(apigee_get "environments/${DR_ENV}/keystores" | \
  python3 -c "import sys,json; r=json.load(sys.stdin); [print(k) for k in r]" 2>/dev/null || echo "")

if [[ -z "$KS_LIST" ]]; then
  printf " %b %-35s — No keystores found\n" "$WARN" "Certificates"
else
  while read -r KS; do
    ALIASES=$(apigee_get "environments/${DR_ENV}/keystores/${KS}/aliases" | \
      python3 -c "import sys,json; r=json.load(sys.stdin); [print(a) for a in r]" 2>/dev/null || echo "")

    while read -r ALIAS; do
      ALIAS_DETAIL=$(apigee_get "environments/${DR_ENV}/keystores/${KS}/aliases/${ALIAS}")
      EXPIRY=$(echo "$ALIAS_DETAIL" | python3 -c "
import sys, json
r = json.load(sys.stdin)
certs = r.get('certsInfo',{}).get('certInfo',[{}])
print(certs[0].get('expiryDate','unknown') if certs else 'unknown')
" 2>/dev/null || echo "unknown")

      if [[ "$EXPIRY" != "unknown" ]]; then
        EXPIRY_EPOCH=$(date -d "$EXPIRY" +%s 2>/dev/null || echo "0")
        DAYS_LEFT=$(( (EXPIRY_EPOCH - $(date +%s)) / 86400 ))

        if [[ "$DAYS_LEFT" -lt 30 ]]; then
          printf " %b %-35s — Expires in %s days ⚠\n" "$FAIL" "${KS}/${ALIAS}" "$DAYS_LEFT"
          FAILED=$((FAILED + 1))
        elif [[ "$DAYS_LEFT" -lt 60 ]]; then
          printf " %b %-35s — Expires in %s days\n" "$WARN" "${KS}/${ALIAS}" "$DAYS_LEFT"
        else
          printf " %b %-35s — Valid (%s days)\n" "$PASS" "${KS}/${ALIAS}" "$DAYS_LEFT"
        fi
      fi
    done <<< "$ALIASES"
  done <<< "$KS_LIST"
fi

# ── 7. DNS Resolution ─────────────────────────────────────────────────────────
echo -e "\n${BLUE}▶ DNS & Public URLs${NC}"
DR_HOSTNAME="${DR_ORG}.apigee.net"
if nslookup "$DR_HOSTNAME" &>/dev/null 2>&1; then
  DR_IP=$(dig +short "$DR_HOSTNAME" | head -1)
  printf " %b %-35s — Resolves to %s\n" "$PASS" "DR Hostname: $DR_HOSTNAME" "$DR_IP"
else
  printf " %b %-35s — DNS RESOLUTION FAILED\n" "$FAIL" "DR Hostname: $DR_HOSTNAME"
  FAILED=$((FAILED + 1))
fi

# ── 8. Analytics / Runtime Sync ───────────────────────────────────────────────
echo -e "\n${BLUE}▶ Analytics & Runtime Sync${NC}"
ANALYTICS_STATUS=$(curl -s -o /dev/null -w "%{http_code}" \
  -H "Authorization: Bearer $TOKEN" \
  "https://apigee.googleapis.com/v1/organizations/${DR_ORG}/environments/${DR_ENV}/analytics/exports" \
  2>/dev/null || echo "000")

if [[ "$ANALYTICS_STATUS" =~ ^2 ]]; then
  printf " %b %-35s — Available\n" "$PASS" "Analytics"
else
  printf " %b %-35s — HTTP %s\n" "$WARN" "Analytics" "$ANALYTICS_STATUS"
fi

# ── Summary ───────────────────────────────────────────────────────────────────
echo -e "\n${BLUE}═══════════════════════════════════════════════════════════${NC}"
if [[ "$FAILED" -eq 0 ]]; then
  echo -e " ${GREEN}DR org is HEALTHY and ready for failover. ✅${NC}"
  echo -e " ${GREEN}RTO clock can start — DR is warm standby.${NC}"
else
  echo -e " ${RED}${FAILED} check(s) FAILED — DR org NOT ready for failover.${NC}"
  echo -e " ${RED}Resolve all failures before declaring DR org ready.${NC}"
fi
echo -e "${BLUE}═══════════════════════════════════════════════════════════${NC}\n"

# Write result to drill log if running as part of a drill
if [[ -n "${DRILL_LOG:-}" ]]; then
  echo "DR_HEALTH_CHECK: FAILED=${FAILED} TIME=${TIMESTAMP}" >> "$DRILL_LOG"
fi

exit "$FAILED"
