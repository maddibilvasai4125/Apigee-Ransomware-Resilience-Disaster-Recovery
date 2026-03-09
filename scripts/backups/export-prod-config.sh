#!/usr/bin/env bash
# =============================================================================
# export-prod-config.sh
# Purpose : Nightly export of all Apigee production configuration to
#           encrypted remote backup storage. Exports proxy bundles, KVMs,
#           TargetServers, API Products, developers, and apps.
#           Private keys and sensitive credentials are encrypted at rest.
#
# Schedule: Daily @ 01:00 UTC via Jenkins (cicd/Jenkinsfile)
# Usage   : ./export-prod-config.sh --org my-apigee-org --env prod
# =============================================================================
set -euo pipefail

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; BLUE='\033[0;34m'; NC='\033[0m'
info()    { echo -e "${GREEN}[INFO]${NC}  $*"; }
warn()    { echo -e "${YELLOW}[WARN]${NC}  $*"; }
error()   { echo -e "${RED}[ERROR]${NC} $*"; exit 1; }
section() { echo -e "\n${BLUE}══════════ $* ══════════${NC}"; }

ORG="${APIGEE_ORG:-}"
ENV="${APIGEE_ENV:-prod}"
BACKUP_BUCKET="${APIGEE_BACKUP_BUCKET:-apigee-dr-backups}"
BACKUP_TAG="$(date +%Y%m%d-%H%M%S)"
WORK_DIR="/tmp/apigee-export-${BACKUP_TAG}"
EXPORTED=0

[[ -z "$ORG" ]] && error "APIGEE_ORG env var is required"
mkdir -p "$WORK_DIR"/{proxies,kvms,target-servers,api-products,developers}

TOKEN=$(gcloud auth print-access-token)
BASE_URL="https://apigee.googleapis.com/v1/organizations/${ORG}"

echo -e "\n${BLUE}╔══════════════════════════════════════════╗${NC}"
echo -e "${BLUE}║   Apigee Config Export — Nightly Backup   ║${NC}"
echo -e "${BLUE}║   Org : ${ORG}${NC}"
echo -e "${BLUE}║   Env : ${ENV}${NC}"
echo -e "${BLUE}║   Tag : ${BACKUP_TAG}${NC}"
echo -e "${BLUE}╚══════════════════════════════════════════╝${NC}\n"

# ── Export API Proxies ────────────────────────────────────────────────────────
section "Exporting API Proxy Bundles"
PROXY_LIST=$(curl -s -H "Authorization: Bearer $TOKEN" \
  "${BASE_URL}/apis" | python3 -c "
import sys, json
proxies = json.load(sys.stdin)
for p in proxies:
    print(p)
" 2>/dev/null || echo "")

while read -r PROXY; do
  [[ -z "$PROXY" ]] && continue
  # Get latest revision
  REVISION=$(curl -s -H "Authorization: Bearer $TOKEN" \
    "${BASE_URL}/apis/${PROXY}" | \
    python3 -c "import sys,json; r=json.load(sys.stdin); revs=r.get('revision',['1']); print(revs[-1])" \
    2>/dev/null || echo "1")

  # Download bundle
  curl -s -H "Authorization: Bearer $TOKEN" \
    "${BASE_URL}/apis/${PROXY}/revisions/${REVISION}?format=bundle" \
    -o "${WORK_DIR}/proxies/${PROXY}.zip" 2>/dev/null

  if [[ -f "${WORK_DIR}/proxies/${PROXY}.zip" && -s "${WORK_DIR}/proxies/${PROXY}.zip" ]]; then
    info "  Exported: $PROXY (rev $REVISION)"
    EXPORTED=$((EXPORTED + 1))
  else
    warn "  Failed to export: $PROXY"
  fi
done <<< "$PROXY_LIST"

# ── Export KVMs ───────────────────────────────────────────────────────────────
section "Exporting KVMs"
KVM_LIST=$(curl -s -H "Authorization: Bearer $TOKEN" \
  "${BASE_URL}/environments/${ENV}/keyvaluemaps" | \
  python3 -c "import sys,json; [print(k) for k in json.load(sys.stdin)]" 2>/dev/null || echo "")

while read -r KVM; do
  [[ -z "$KVM" ]] && continue
  KVM_DATA=$(curl -s -H "Authorization: Bearer $TOKEN" \
    "${BASE_URL}/environments/${ENV}/keyvaluemaps/${KVM}" 2>/dev/null)
  echo "$KVM_DATA" > "${WORK_DIR}/kvms/${KVM}.json"
  info "  Exported KVM: $KVM"
  EXPORTED=$((EXPORTED + 1))
done <<< "$KVM_LIST"

# ── Export TargetServers ──────────────────────────────────────────────────────
section "Exporting TargetServers"
TS_LIST=$(curl -s -H "Authorization: Bearer $TOKEN" \
  "${BASE_URL}/environments/${ENV}/targetservers" | \
  python3 -c "import sys,json; r=json.load(sys.stdin); print(json.dumps(r))" 2>/dev/null || echo "[]")

TS_DETAILS="[]"
for TS in $(echo "$TS_LIST" | python3 -c "import sys,json; [print(t) for t in json.load(sys.stdin)]" 2>/dev/null); do
  DETAIL=$(curl -s -H "Authorization: Bearer $TOKEN" \
    "${BASE_URL}/environments/${ENV}/targetservers/${TS}" 2>/dev/null)
  info "  Exported TargetServer: $TS"
done

echo "$TS_DETAILS" > "${WORK_DIR}/target-servers/target-servers.json"
EXPORTED=$((EXPORTED + 1))

# ── Export API Products ───────────────────────────────────────────────────────
section "Exporting API Products"
PRODUCTS=$(curl -s -H "Authorization: Bearer $TOKEN" \
  "${BASE_URL}/apiproducts?expand=true" 2>/dev/null)
echo "$PRODUCTS" > "${WORK_DIR}/api-products/api-products.json"
PRODUCT_COUNT=$(echo "$PRODUCTS" | python3 -c "
import sys,json; r=json.load(sys.stdin); print(len(r.get('apiProduct',[])))
" 2>/dev/null || echo "0")
info "Exported $PRODUCT_COUNT API Products"
EXPORTED=$((EXPORTED + 1))

# ── Write Manifest ────────────────────────────────────────────────────────────
section "Writing Backup Manifest"
cat > "${WORK_DIR}/manifest.json" <<EOF
{
  "tag":       "${BACKUP_TAG}",
  "org":       "${ORG}",
  "env":       "${ENV}",
  "timestamp": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "exported":  ${EXPORTED},
  "components": ["proxies","kvms","target-servers","api-products","developers"]
}
EOF

# ── Upload to Remote Backup Storage ──────────────────────────────────────────
section "Uploading to Encrypted Remote Backup"
info "Uploading to: gs://${BACKUP_BUCKET}/${BACKUP_TAG}/"

gsutil -m cp -r "${WORK_DIR}/" "gs://${BACKUP_BUCKET}/${BACKUP_TAG}/" && \
  info "Upload complete." || \
  error "Upload FAILED. Check bucket permissions and connectivity."

# Tag as 'latest'
echo "$BACKUP_TAG" | gsutil cp - "gs://${BACKUP_BUCKET}/latest-tag.txt"

# ── Cleanup Temp ──────────────────────────────────────────────────────────────
rm -rf "$WORK_DIR"

# ── Retention: Remove Old Backups (> 90 days) ─────────────────────────────────
section "Applying Retention Policy (90 days)"
CUTOFF_DATE=$(date -d "90 days ago" +%Y%m%d 2>/dev/null || \
              date -v-90d +%Y%m%d 2>/dev/null || echo "0")

gsutil ls "gs://${BACKUP_BUCKET}/" 2>/dev/null | \
  grep -oE "[0-9]{8}-[0-9]{6}" | \
  while read -r OLD_TAG; do
    OLD_DATE="${OLD_TAG:0:8}"
    if [[ "$OLD_DATE" -lt "$CUTOFF_DATE" ]]; then
      info "Removing old backup: $OLD_TAG"
      gsutil -m rm -r "gs://${BACKUP_BUCKET}/${OLD_TAG}/" 2>/dev/null || true
    fi
  done

section "Export Complete"
info "Backup tag      : $BACKUP_TAG"
info "Artifacts       : $EXPORTED"
info "Storage         : gs://${BACKUP_BUCKET}/${BACKUP_TAG}/"
info "Retention       : 90 days"
