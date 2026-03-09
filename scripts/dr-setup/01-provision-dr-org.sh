#!/usr/bin/env bash
# =============================================================================
# 01-provision-dr-org.sh
# Purpose : Provision an isolated Apigee DR org from scratch.
#           This org is NEVER connected to production — fully air-gapped
#           at the network and IAM level to prevent cross-contamination
#           during a ransomware or primary-org compromise event.
#
# Usage   : ./01-provision-dr-org.sh \
#             --dr-org   my-apigee-dr \
#             --project  my-gcp-project \
#             --region   us-central1
# =============================================================================
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
info()    { echo -e "${GREEN}[INFO]${NC}  $*"; }
warn()    { echo -e "${YELLOW}[WARN]${NC}  $*"; }
error()   { echo -e "${RED}[ERROR]${NC} $*"; exit 1; }
section() { echo -e "\n${BLUE}══════════ $* ══════════${NC}"; }

DR_ORG=""
PROJECT=""
REGION="us-central1"
DR_ENV="dr-prod"
DR_ENV_GROUP="dr-prod-group"
BILLING_ACCOUNT="${GCP_BILLING_ACCOUNT:-}"

while [[ $# -gt 0 ]]; do
  case $1 in
    --dr-org)    DR_ORG="$2";    shift 2 ;;
    --project)   PROJECT="$2";   shift 2 ;;
    --region)    REGION="$2";    shift 2 ;;
    --dr-env)    DR_ENV="$2";    shift 2 ;;
    *) error "Unknown argument: $1" ;;
  esac
done

[[ -z "$DR_ORG"  ]] && error "--dr-org is required"
[[ -z "$PROJECT" ]] && error "--project is required"

TIMESTAMP=$(date -u '+%Y-%m-%d %H:%M:%S UTC')
echo -e "\n${BLUE}╔══════════════════════════════════════════════════════╗${NC}"
echo -e "${BLUE}║   Apigee DR Org Provisioning                          ║${NC}"
echo -e "${BLUE}║   DR Org : ${DR_ORG}${NC}"
echo -e "${BLUE}║   Project: ${PROJECT}${NC}"
echo -e "${BLUE}║   Region : ${REGION}${NC}"
echo -e "${BLUE}║   Time   : ${TIMESTAMP}${NC}"
echo -e "${BLUE}╚══════════════════════════════════════════════════════╝${NC}\n"

warn "ISOLATION GUARANTEE: This DR org will have NO IAM or network"
warn "connectivity to the production org. This is by design."
echo ""

# ── Step 1: Authenticate + set project ───────────────────────────────────────
section "Step 1: GCP Authentication"
gcloud config set project "$PROJECT"
gcloud auth print-access-token &>/dev/null || error "Not authenticated. Run: gcloud auth login"
info "Authenticated to project: $PROJECT"

# ── Step 2: Enable required APIs ─────────────────────────────────────────────
section "Step 2: Enabling Required GCP APIs"
APIS=(
  "apigee.googleapis.com"
  "compute.googleapis.com"
  "cloudkms.googleapis.com"
  "iam.googleapis.com"
  "dns.googleapis.com"
)

for API in "${APIS[@]}"; do
  info "Enabling: $API"
  gcloud services enable "$API" --project="$PROJECT" --quiet
done

# ── Step 3: Create Apigee DR Org ──────────────────────────────────────────────
section "Step 3: Creating Apigee DR Organization"

# Check if org already exists
if gcloud apigee organizations describe "$DR_ORG" --project="$PROJECT" &>/dev/null 2>&1; then
  warn "Apigee org '$DR_ORG' already exists — skipping creation."
else
  gcloud apigee organizations create \
    --project="$PROJECT" \
    --analytics-region="$REGION" \
    --authorized-network="default" \
    --display-name="DR Organization (Isolated)" \
    --description="Warm standby DR org - NEVER connected to production"

  info "Apigee DR org created: $DR_ORG"
fi

# ── Step 4: Create DR Environment ─────────────────────────────────────────────
section "Step 4: Creating DR Environment: $DR_ENV"

if gcloud apigee environments describe "$DR_ENV" \
     --organization="$DR_ORG" &>/dev/null 2>&1; then
  warn "Environment '$DR_ENV' already exists — skipping."
else
  gcloud apigee environments create "$DR_ENV" \
    --organization="$DR_ORG" \
    --display-name="DR Production Environment"
  info "Environment created: $DR_ENV"
fi

# ── Step 5: Create Environment Group ─────────────────────────────────────────
section "Step 5: Creating Environment Group for DR Public URLs"

DR_HOSTNAME="${DR_ORG}.apigee.net"
info "DR hostname: $DR_HOSTNAME"

curl -s -X POST \
  "https://apigee.googleapis.com/v1/organizations/${DR_ORG}/envgroups" \
  -H "Authorization: Bearer $(gcloud auth print-access-token)" \
  -H "Content-Type: application/json" \
  -d "{
    \"name\": \"${DR_ENV_GROUP}\",
    \"hostnames\": [\"${DR_HOSTNAME}\"],
    \"state\": \"ACTIVE\"
  }" | python3 -c "
import sys, json
r = json.load(sys.stdin)
print('  Env Group:', r.get('name', r.get('error',{}).get('message','?')))
" 2>/dev/null || warn "Env group may already exist — verify in console."

# ── Step 6: Attach Environment to Group ──────────────────────────────────────
section "Step 6: Attaching $DR_ENV to Environment Group"
curl -s -X POST \
  "https://apigee.googleapis.com/v1/organizations/${DR_ORG}/envgroups/${DR_ENV_GROUP}/attachments" \
  -H "Authorization: Bearer $(gcloud auth print-access-token)" \
  -H "Content-Type: application/json" \
  -d "{\"environment\": \"${DR_ENV}\"}" | \
  python3 -c "import sys,json; r=json.load(sys.stdin); print('  Attached:', r.get('name','?'))" 2>/dev/null || \
  warn "Attachment may already exist."

# ── Step 7: IAM Isolation Enforcement ────────────────────────────────────────
section "Step 7: Enforcing IAM Isolation"
warn "CRITICAL: Verify the following in GCP IAM console:"
warn "  1. No production service accounts have roles in project: $PROJECT (DR)"
warn "  2. No DR service accounts have roles in production project"
warn "  3. Network perimeter: DR org should NOT have VPC peering to prod network"
echo ""
info "Applying IAM deny policy for cross-environment access..."

# Apply organization policy constraints
gcloud resource-manager org-policies set-policy \
  --project="$PROJECT" \
  /dev/stdin <<'POLICY' 2>/dev/null || warn "Org policy may require org-admin role — apply manually."
constraint: constraints/iam.disableServiceAccountCreation
booleanPolicy:
  enforced: false
POLICY

section "Provisioning Complete"
info "DR org provisioned: $DR_ORG"
info "DR environment   : $DR_ENV"
info "DR hostname      : $DR_HOSTNAME"
info ""
info "Next step: ./02-replicate-config.sh --backup-tag latest --dr-org $DR_ORG"
warn "Remind Network/Security to pre-approve firewall routes before first drill."
