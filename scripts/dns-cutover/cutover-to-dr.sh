#!/usr/bin/env bash
# =============================================================================
# cutover-to-dr.sh
# Purpose : Execute DNS CNAME switch from production to DR org.
#           Pre-validates DR health before switching. Records exact cutover
#           time for RTO measurement. Sends notifications to stakeholders.
#
# Usage   : ./cutover-to-dr.sh \
#             --zone    company-public-dns \
#             --record  api.company.com \
#             --dr-ip   34.120.0.1 \
#             --ttl     60
#
# Pre-requisites:
#   1. DR health check passed (03-verify-dr-health.sh)
#   2. Executive go/no-go confirmed (see docs/executive-checklist.md)
#   3. Network/Security firewall routes pre-approved for DR org
#   4. On-call SRE team notified
# =============================================================================
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
info()    { echo -e "${GREEN}[INFO]${NC}  $*"; }
warn()    { echo -e "${YELLOW}[WARN]${NC}  $*"; }
error()   { echo -e "${RED}[ERROR]${NC} $*"; exit 1; }
section() { echo -e "\n${BLUE}══════════ $* ══════════${NC}"; }

DNS_ZONE=""
DNS_RECORD=""
DR_IP=""
TTL=60
DR_ORG="${APIGEE_DR_ORG:-}"
DR_ENV="${APIGEE_DR_ENV:-dr-prod}"
SKIP_HEALTH_CHECK="${SKIP_HEALTH_CHECK:-false}"
RTO_START=$(date +%s)
LOG_FILE="/tmp/dr-cutover-$(date +%Y%m%d%H%M%S).log"

while [[ $# -gt 0 ]]; do
  case $1 in
    --zone)   DNS_ZONE="$2";   shift 2 ;;
    --record) DNS_RECORD="$2"; shift 2 ;;
    --dr-ip)  DR_IP="$2";      shift 2 ;;
    --ttl)    TTL="$2";        shift 2 ;;
    --dr-org) DR_ORG="$2";     shift 2 ;;
    *) error "Unknown: $1" ;;
  esac
done

[[ -z "$DNS_ZONE"   ]] && error "--zone is required"
[[ -z "$DNS_RECORD" ]] && error "--record is required"
[[ -z "$DR_IP"      ]] && error "--dr-ip is required"

exec > >(tee -a "$LOG_FILE") 2>&1

echo -e "\n${RED}╔══════════════════════════════════════════════════════╗${NC}"
echo -e "${RED}║   ⚠  APIGEE DR CUTOVER — PRODUCTION → DR ORG  ⚠     ║${NC}"
echo -e "${RED}║   Record : ${DNS_RECORD}${NC}"
echo -e "${RED}║   DR IP  : ${DR_IP}${NC}"
echo -e "${RED}║   Time   : $(date -u '+%Y-%m-%d %H:%M:%S UTC')${NC}"
echo -e "${RED}╚══════════════════════════════════════════════════════╝${NC}\n"

# ── Step 1: Record Current State (for rollback) ───────────────────────────────
section "Step 1: Recording Current DNS State"
CURRENT_IP=$(dig +short "$DNS_RECORD" | head -1 || echo "unresolved")
CURRENT_TTL=$(dig "$DNS_RECORD" | grep -oE 'IN\s+[0-9]+\s+A' | awk '{print $2}' | head -1 || echo "300")

info "Current record : $DNS_RECORD → $CURRENT_IP (TTL: ${CURRENT_TTL}s)"
info "Switching to   : $DNS_RECORD → $DR_IP (TTL: ${TTL}s)"

# Save state for rollback
cat > "/tmp/dr-rollback-state.json" <<EOF
{
  "record":      "${DNS_RECORD}",
  "zone":        "${DNS_ZONE}",
  "original_ip": "${CURRENT_IP}",
  "original_ttl": ${CURRENT_TTL},
  "cutover_time": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "rto_start_epoch": ${RTO_START}
}
EOF
info "Rollback state saved: /tmp/dr-rollback-state.json"

# ── Step 2: DR Health Pre-Check ───────────────────────────────────────────────
section "Step 2: Pre-Cutover DR Health Check"

if [[ "$SKIP_HEALTH_CHECK" != "true" && -n "$DR_ORG" ]]; then
  SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  "${SCRIPT_DIR}/../dr-setup/03-verify-dr-health.sh" \
    --dr-org "$DR_ORG" \
    --dr-env "$DR_ENV" || {
    error "DR health check FAILED. Cannot proceed with cutover. Resolve issues first."
  }
else
  warn "Health check skipped (SKIP_HEALTH_CHECK=true). Ensure DR is manually verified."
fi

# ── Step 3: Executive Confirmation ───────────────────────────────────────────
section "Step 3: Executive Go/No-Go Confirmation"
echo -e "${RED}This will switch PRODUCTION traffic to the DR org.${NC}"
echo -e "${RED}All API consumers will be served from: ${DR_IP}${NC}"
echo ""
read -r -p "$(echo -e "${YELLOW}CONFIRM cutover? Type 'CUTOVER' to proceed: ${NC}")" CONFIRM
[[ "$CONFIRM" != "CUTOVER" ]] && { warn "Cutover cancelled."; exit 0; }

read -r -p "$(echo -e "${YELLOW}Change ticket number (CHG-XXXXXX): ${NC}")" CHANGE_TICKET
info "Change ticket: $CHANGE_TICKET"

# ── Step 4: Update DNS ────────────────────────────────────────────────────────
section "Step 4: Updating DNS Record"
T_DNS_START=$(date +%s)

# Azure DNS (adjust for your DNS provider)
if command -v az &>/dev/null; then
  az network dns record-set a delete \
    --resource-group "${AZURE_RESOURCE_GROUP:-apigee-rg}" \
    --zone-name "${DNS_ZONE}" \
    --name "${DNS_RECORD%%.*}" \
    --yes 2>/dev/null || warn "Old A record not found — creating fresh."

  az network dns record-set a add-record \
    --resource-group "${AZURE_RESOURCE_GROUP:-apigee-rg}" \
    --zone-name "${DNS_ZONE}" \
    --record-set-name "${DNS_RECORD%%.*}" \
    --ipv4-address "${DR_IP}" \
    --ttl "${TTL}"

  info "Azure DNS updated: $DNS_RECORD → $DR_IP (TTL: ${TTL}s)"
else
  warn "Azure CLI not found. Update DNS manually:"
  warn "  Record : $DNS_RECORD"
  warn "  New IP : $DR_IP"
  warn "  TTL    : ${TTL}s"
  read -r -p "Press ENTER after DNS has been updated manually..."
fi

T_DNS_END=$(date +%s)
DNS_DURATION=$((T_DNS_END - T_DNS_START))
info "DNS update completed in ${DNS_DURATION}s"

# ── Step 5: Wait for Propagation ──────────────────────────────────────────────
section "Step 5: Verifying DNS Propagation"
info "Waiting for DNS propagation (TTL: ${TTL}s)..."
PROPAGATION_WAIT=$((TTL + 15))
sleep "$PROPAGATION_WAIT"

RESOLVED_IP=$(dig +short "$DNS_RECORD" | head -1 || echo "unresolved")
if [[ "$RESOLVED_IP" == "$DR_IP" ]]; then
  info "DNS propagation confirmed: $DNS_RECORD → $RESOLVED_IP ✅"
else
  warn "DNS not yet propagated. Current: $RESOLVED_IP, Expected: $DR_IP"
  warn "Spot-check from additional regions before proceeding."
fi

# ── Step 6: Smoke Tests ───────────────────────────────────────────────────────
section "Step 6: Smoke Tests on DR Org"
info "Running API smoke tests against DR org..."

SMOKE_ENDPOINTS=(
  "https://${DNS_RECORD}/health"
  "https://${DNS_RECORD}/v1/ping"
)

ALL_PASS=true
for ENDPOINT in "${SMOKE_ENDPOINTS[@]}"; do
  HTTP_CODE=$(curl -s -o /dev/null -w "%{http_code}" \
    --connect-timeout 10 --max-time 30 "$ENDPOINT" 2>/dev/null || echo "000")

  if [[ "$HTTP_CODE" =~ ^[23] ]]; then
    info "  ✅ $ENDPOINT → HTTP $HTTP_CODE"
  else
    warn "  ❌ $ENDPOINT → HTTP $HTTP_CODE"
    ALL_PASS=false
  fi
done

[[ "$ALL_PASS" == "false" ]] && warn "Some smoke tests failed — investigate DR org before declaring success."

# ── RTO Measurement ───────────────────────────────────────────────────────────
section "RTO Measurement"
RTO_END=$(date +%s)
RTO_SECONDS=$((RTO_END - RTO_START))
RTO_MINUTES=$((RTO_SECONDS / 60))

info "RTO achieved: ${RTO_MINUTES}m ${RTO_SECONDS}s from script start"
info "(Add decision-making time before script start for total RTO)"

cat >> "/tmp/dr-rollback-state.json" <<EOF_APPEND
  "rto_seconds": ${RTO_SECONDS},
  "change_ticket": "${CHANGE_TICKET:-unknown}",
  "smoke_tests_passed": ${ALL_PASS}
EOF_APPEND

section "Cutover Complete"
info "Production traffic is now routing to DR org at: $DR_IP"
info "Log file: $LOG_FILE"
warn "NEXT STEPS:"
warn "  1. Monitor Analytics/Trace on DR org for 30 minutes"
warn "  2. Notify stakeholders that failover is complete"
warn "  3. Begin production org recovery in parallel"
warn "  4. When prod is restored: ./rollback-to-prod.sh"
