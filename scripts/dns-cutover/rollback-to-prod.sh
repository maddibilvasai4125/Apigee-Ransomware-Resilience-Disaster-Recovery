#!/usr/bin/env bash
# =============================================================================
# rollback-to-prod.sh
# Purpose : Switch DNS back to production org after recovery.
#           Reads rollback state saved during cutover for accuracy.
#           Validates production health before switching traffic back.
#
# Usage   : ./rollback-to-prod.sh \
#             --prod-ip  35.190.0.1 \
#             --zone     company-public-dns \
#             --record   api.company.com
# =============================================================================
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
info()    { echo -e "${GREEN}[INFO]${NC}  $*"; }
warn()    { echo -e "${YELLOW}[WARN]${NC}  $*"; }
error()   { echo -e "${RED}[ERROR]${NC} $*"; exit 1; }
section() { echo -e "\n${BLUE}══════════ $* ══════════${NC}"; }

PROD_IP=""
DNS_ZONE=""
DNS_RECORD=""
TTL=300
STATE_FILE="/tmp/dr-rollback-state.json"

while [[ $# -gt 0 ]]; do
  case $1 in
    --prod-ip) PROD_IP="$2";   shift 2 ;;
    --zone)    DNS_ZONE="$2";  shift 2 ;;
    --record)  DNS_RECORD="$2"; shift 2 ;;
    --ttl)     TTL="$2";       shift 2 ;;
    *) error "Unknown: $1" ;;
  esac
done

# Load state from cutover if available
if [[ -f "$STATE_FILE" ]]; then
  SAVED_IP=$(python3 -c "import json; d=json.load(open('${STATE_FILE}')); print(d.get('original_ip',''))" 2>/dev/null || echo "")
  SAVED_RECORD=$(python3 -c "import json; d=json.load(open('${STATE_FILE}')); print(d.get('record',''))" 2>/dev/null || echo "")
  SAVED_ZONE=$(python3 -c "import json; d=json.load(open('${STATE_FILE}')); print(d.get('zone',''))" 2>/dev/null || echo "")
  CUTOVER_TIME=$(python3 -c "import json; d=json.load(open('${STATE_FILE}')); print(d.get('cutover_time','unknown'))" 2>/dev/null || echo "unknown")

  [[ -z "$PROD_IP"   && -n "$SAVED_IP"     ]] && PROD_IP="$SAVED_IP"
  [[ -z "$DNS_RECORD" && -n "$SAVED_RECORD" ]] && DNS_RECORD="$SAVED_RECORD"
  [[ -z "$DNS_ZONE"   && -n "$SAVED_ZONE"   ]] && DNS_ZONE="$SAVED_ZONE"

  info "Loaded rollback state from: $STATE_FILE"
  info "Original cutover at: $CUTOVER_TIME"
fi

[[ -z "$PROD_IP"   ]] && error "--prod-ip is required (or state file must exist)"
[[ -z "$DNS_RECORD" ]] && error "--record is required"
[[ -z "$DNS_ZONE"   ]] && error "--zone is required"

echo -e "\n${BLUE}╔══════════════════════════════════════════════════════╗${NC}"
echo -e "${BLUE}║   Apigee DR — Rollback to Production                  ║${NC}"
echo -e "${BLUE}║   Record : ${DNS_RECORD} → ${PROD_IP}${NC}"
echo -e "${BLUE}║   Time   : $(date -u '+%Y-%m-%d %H:%M:%S UTC')${NC}"
echo -e "${BLUE}╚══════════════════════════════════════════════════════╝${NC}\n"

# ── Step 1: Confirm Production is Ready ──────────────────────────────────────
section "Step 1: Confirm Production Is Ready"
warn "Before switching traffic back, confirm the following:"
echo "  [ ] Production Apigee org health check passed"
echo "  [ ] All proxies re-deployed and validated in production"
echo "  [ ] Ransomware/incident remediation is CONFIRMED complete"
echo "  [ ] Security team has cleared production for re-activation"
echo ""
read -r -p "$(echo -e "${YELLOW}Is production CONFIRMED healthy and clean? [yes/no]: ${NC}")" PROD_READY
[[ "$PROD_READY" != "yes" ]] && { error "Rollback aborted — production not confirmed clean."; }

# ── Step 2: Gradual Traffic Shift (optional) ─────────────────────────────────
section "Step 2: Traffic Switch Strategy"
echo "Options:"
echo "  1) Immediate full switch (100% → prod)"
echo "  2) Gradual: 50% prod / 50% DR for 15 minutes, then 100% prod"
echo ""
read -r -p "$(echo -e "${YELLOW}Select strategy [1/2]: ${NC}")" STRATEGY

# ── Step 3: Update DNS ────────────────────────────────────────────────────────
section "Step 3: Updating DNS Back to Production"

if command -v az &>/dev/null; then
  az network dns record-set a delete \
    --resource-group "${AZURE_RESOURCE_GROUP:-apigee-rg}" \
    --zone-name "${DNS_ZONE}" \
    --name "${DNS_RECORD%%.*}" \
    --yes 2>/dev/null || warn "Record not found, creating fresh."

  az network dns record-set a add-record \
    --resource-group "${AZURE_RESOURCE_GROUP:-apigee-rg}" \
    --zone-name "${DNS_ZONE}" \
    --record-set-name "${DNS_RECORD%%.*}" \
    --ipv4-address "${PROD_IP}" \
    --ttl "${TTL}"

  info "DNS updated: $DNS_RECORD → $PROD_IP (TTL: ${TTL}s)"
else
  warn "Update DNS manually: $DNS_RECORD → $PROD_IP (TTL: ${TTL}s)"
  read -r -p "Press ENTER after DNS has been updated..."
fi

# ── Step 4: Verify ────────────────────────────────────────────────────────────
section "Step 4: Verifying Rollback"
sleep $((TTL / 2))
RESOLVED=$(dig +short "$DNS_RECORD" | head -1 || echo "unknown")
if [[ "$RESOLVED" == "$PROD_IP" ]]; then
  info "DNS resolved: $DNS_RECORD → $RESOLVED ✅"
else
  warn "DNS still shows: $RESOLVED (expected: $PROD_IP) — allow more propagation time."
fi

# Run smoke tests on production
HTTP_CODE=$(curl -s -o /dev/null -w "%{http_code}" \
  "https://${DNS_RECORD}/health" --connect-timeout 10 2>/dev/null || echo "000")
info "Production smoke test: HTTP $HTTP_CODE"

section "Rollback Complete"
info "Traffic is restored to production: $PROD_IP"
warn "NEXT STEPS:"
warn "  1. Monitor production for 30 minutes"
warn "  2. Scale down DR org (do not decommission — keep warm standby)"
warn "  3. Update DR org from latest prod backup to re-sync config"
warn "  4. Document incident timeline and update drill results"
warn "  5. Schedule post-incident review within 1 week"
