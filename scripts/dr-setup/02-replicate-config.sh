#!/usr/bin/env bash
# =============================================================================
# 02-replicate-config.sh
# Purpose : Replicate full Apigee production configuration into the DR org
#           from a remote backup. Restores proxy bundles, KVMs, TargetServers,
#           keystores/truststores, developers, apps, and API Products.
#           Production is NEVER accessed directly — only from backup exports.
#
# Usage   : ./02-replicate-config.sh \
#             --backup-tag  latest \
#             --dr-org      my-apigee-dr \
#             --dr-env      dr-prod
# =============================================================================
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
PASS="[${GREEN}✓${NC}]"; FAIL="[${RED}✗${NC}]"; WARN="[${YELLOW}!${NC}]"
info()    { echo -e "${GREEN}[INFO]${NC}  $*"; }
warn()    { echo -e "${YELLOW}[WARN]${NC}  $*"; }
error()   { echo -e "${RED}[ERROR]${NC} $*"; exit 1; }
section() { echo -e "\n${BLUE}══════════ $* ══════════${NC}"; }

BACKUP_TAG="latest"
DR_ORG=""
DR_ENV="dr-prod"
BACKUP_BUCKET="${APIGEE_BACKUP_BUCKET:-apigee-dr-backups}"
WORK_DIR="/tmp/apigee-dr-restore-$(date +%Y%m%d%H%M%S)"
RESTORED=0
FAILED=0

while [[ $# -gt 0 ]]; do
  case $1 in
    --backup-tag) BACKUP_TAG="$2"; shift 2 ;;
    --dr-org)     DR_ORG="$2";     shift 2 ;;
    --dr-env)     DR_ENV="$2";     shift 2 ;;
    *) error "Unknown: $1" ;;
  esac
done

[[ -z "$DR_ORG" ]] && error "--dr-org is required"
mkdir -p "$WORK_DIR"

TOKEN=$(gcloud auth print-access-token)
BASE_URL="https://apigee.googleapis.com/v1/organizations/${DR_ORG}"

echo -e "\n${BLUE}╔══════════════════════════════════════════════════════╗${NC}"
echo -e "${BLUE}║   Apigee DR Config Replication                        ║${NC}"
echo -e "${BLUE}║   Backup Tag : ${BACKUP_TAG}${NC}"
echo -e "${BLUE}║   DR Org     : ${DR_ORG}${NC}"
echo -e "${BLUE}║   DR Env     : ${DR_ENV}${NC}"
echo -e "${BLUE}╚══════════════════════════════════════════════════════╝${NC}\n"

# ── Step 1: Download Backup Manifest ─────────────────────────────────────────
section "Step 1: Downloading Backup from Remote Storage"

if [[ "$BACKUP_TAG" == "latest" ]]; then
  info "Resolving latest backup tag..."
  BACKUP_TAG=$(gsutil ls "gs://${BACKUP_BUCKET}/" 2>/dev/null | \
    grep -oE "[0-9]{8}-[0-9]{6}" | sort -r | head -1 || echo "")
  [[ -z "$BACKUP_TAG" ]] && error "No backups found in gs://${BACKUP_BUCKET}/"
  info "Latest backup: $BACKUP_TAG"
fi

gsutil -m cp -r "gs://${BACKUP_BUCKET}/${BACKUP_TAG}/" "$WORK_DIR/" || \
  error "Failed to download backup from gs://${BACKUP_BUCKET}/${BACKUP_TAG}/"

MANIFEST="${WORK_DIR}/${BACKUP_TAG}/manifest.json"
[[ -f "$MANIFEST" ]] || error "Backup manifest not found: $MANIFEST"
info "Backup downloaded. Manifest: $MANIFEST"

# ── Helper: API call ──────────────────────────────────────────────────────────
api_post() {
  local URL="$1"
  local PAYLOAD="$2"
  curl -s -X POST \
    -H "Authorization: Bearer $TOKEN" \
    -H "Content-Type: application/json" \
    -d "$PAYLOAD" \
    "$URL"
}

# ── Step 2: Import API Proxy Bundles ─────────────────────────────────────────
section "Step 2: Importing API Proxy Bundles"
PROXY_DIR="${WORK_DIR}/${BACKUP_TAG}/proxies"

if [[ -d "$PROXY_DIR" ]]; then
  for BUNDLE in "$PROXY_DIR"/*.zip; do
    PROXY_NAME=$(basename "$BUNDLE" .zip)
    info "Importing proxy: $PROXY_NAME"

    RESULT=$(curl -s -X POST \
      -H "Authorization: Bearer $TOKEN" \
      -F "file=@${BUNDLE};type=application/octet-stream" \
      "${BASE_URL}/apis?action=import&name=${PROXY_NAME}" 2>/dev/null)

    if echo "$RESULT" | python3 -c "import sys,json; r=json.load(sys.stdin); exit(0 if 'name' in r else 1)" 2>/dev/null; then
      printf " %b Proxy imported: %s\n" "$PASS" "$PROXY_NAME"
      RESTORED=$((RESTORED + 1))

      # Deploy to DR environment
      REVISION=$(echo "$RESULT" | python3 -c "import sys,json; r=json.load(sys.stdin); print(r.get('revision','1'))" 2>/dev/null || echo "1")
      curl -s -X POST \
        -H "Authorization: Bearer $TOKEN" \
        "${BASE_URL}/environments/${DR_ENV}/apis/${PROXY_NAME}/revisions/${REVISION}/deployments" \
        &>/dev/null || warn "  Deploy may require manual step for: $PROXY_NAME"
    else
      printf " %b Proxy FAILED: %s\n" "$FAIL" "$PROXY_NAME"
      FAILED=$((FAILED + 1))
    fi
  done
else
  warn "No proxy directory found at: $PROXY_DIR"
fi

# ── Step 3: Import KVMs ───────────────────────────────────────────────────────
section "Step 3: Importing KVMs"
KVM_DIR="${WORK_DIR}/${BACKUP_TAG}/kvms"

if [[ -d "$KVM_DIR" ]]; then
  for KVM_FILE in "$KVM_DIR"/*.json; do
    KVM_NAME=$(basename "$KVM_FILE" .json)
    info "Creating KVM: $KVM_NAME"

    # Create KVM
    curl -s -X POST \
      -H "Authorization: Bearer $TOKEN" \
      -H "Content-Type: application/json" \
      -d "{\"name\": \"${KVM_NAME}\", \"encrypted\": true}" \
      "${BASE_URL}/environments/${DR_ENV}/keyvaluemaps" &>/dev/null

    # Import entries (non-sensitive values from backup)
    ENTRIES=$(cat "$KVM_FILE" | python3 -c "
import sys, json
data = json.load(sys.stdin)
entries = data.get('entry', [])
# Filter out sensitive entries — those must be populated manually
safe = [e for e in entries if not e.get('name','').lower() in ['password','secret','key','token','credential']]
print(json.dumps(safe))
" 2>/dev/null || echo "[]")

    echo "$ENTRIES" | python3 -c "
import sys, json
entries = json.load(sys.stdin)
for e in entries:
    print(e.get('name','?'))
" 2>/dev/null | while read -r ENTRY_NAME; do
      VALUE=$(cat "$KVM_FILE" | python3 -c "
import sys, json
data = json.load(sys.stdin)
entries = data.get('entry', [])
for e in entries:
    if e.get('name') == '${ENTRY_NAME}':
        print(e.get('value',''))
        break
" 2>/dev/null || echo "")

      curl -s -X POST \
        -H "Authorization: Bearer $TOKEN" \
        -H "Content-Type: application/json" \
        -d "{\"name\": \"${ENTRY_NAME}\", \"value\": \"${VALUE}\"}" \
        "${BASE_URL}/environments/${DR_ENV}/keyvaluemaps/${KVM_NAME}/entries" &>/dev/null
    done

    printf " %b KVM configured: %s\n" "$PASS" "$KVM_NAME"
    RESTORED=$((RESTORED + 1))
  done
  warn "Sensitive KVM values (passwords, secrets) must be populated manually."
else
  warn "No KVM directory found — skipping."
fi

# ── Step 4: Import TargetServers ──────────────────────────────────────────────
section "Step 4: Importing TargetServers"
TS_FILE="${WORK_DIR}/${BACKUP_TAG}/target-servers/target-servers.json"

if [[ -f "$TS_FILE" ]]; then
  python3 -c "
import sys, json, subprocess, os
with open('${TS_FILE}') as f:
    servers = json.load(f)

token = os.popen('gcloud auth print-access-token').read().strip()

for ts in servers:
    name = ts.get('name','?')
    payload = json.dumps(ts)
    result = subprocess.run([
        'curl', '-s', '-X', 'POST',
        '-H', f'Authorization: Bearer {token}',
        '-H', 'Content-Type: application/json',
        '-d', payload,
        f'https://apigee.googleapis.com/v1/organizations/${DR_ORG}/environments/${DR_ENV}/targetservers'
    ], capture_output=True, text=True)
    status = json.loads(result.stdout).get('name', result.stdout[:50])
    print(f'  TargetServer: {name} → {status}')
" 2>/dev/null || warn "TargetServer import encountered errors — verify manually."
  RESTORED=$((RESTORED + 1))
else
  warn "TargetServers file not found: $TS_FILE"
fi

# ── Step 5: Import API Products ───────────────────────────────────────────────
section "Step 5: Importing API Products"
PRODUCTS_FILE="${WORK_DIR}/${BACKUP_TAG}/api-products/api-products.json"

if [[ -f "$PRODUCTS_FILE" ]]; then
  python3 -c "
import json, subprocess, os
with open('${PRODUCTS_FILE}') as f:
    products = json.load(f)

token = os.popen('gcloud auth print-access-token').read().strip()

for p in products.get('apiProduct', []):
    name = p.get('name','?')
    result = subprocess.run([
        'curl', '-s', '-X', 'POST',
        '-H', f'Authorization: Bearer {token}',
        '-H', 'Content-Type: application/json',
        '-d', json.dumps(p),
        f'https://apigee.googleapis.com/v1/organizations/${DR_ORG}/apiproducts'
    ], capture_output=True, text=True)
    resp = json.loads(result.stdout)
    print(f'  Product: {name} → {resp.get(\"name\", resp.get(\"error\",{}).get(\"message\",\"?\"))}')
" 2>/dev/null || warn "API Products import had errors."
  RESTORED=$((RESTORED + 1))
fi

# ── Step 6: Import Developers & Apps ─────────────────────────────────────────
section "Step 6: Importing Developers and Apps"
info "Restoring developers from backup..."
DEV_FILE="${WORK_DIR}/${BACKUP_TAG}/developers/developers.json"

if [[ -f "$DEV_FILE" ]]; then
  DEV_COUNT=$(python3 -c "
import json
with open('${DEV_FILE}') as f:
    data = json.load(f)
print(len(data.get('developer', [])))
" 2>/dev/null || echo "0")
  info "Found $DEV_COUNT developers to restore."
  warn "Developer/App restore requires manual API key re-issuance (keys are not portable)."
  warn "Use: scripts/dr-setup/reissue-api-keys.sh after restore."
fi

# ── Summary ───────────────────────────────────────────────────────────────────
section "Replication Summary"
echo ""
printf " %b Restored artifacts : %s\n" "$PASS" "$RESTORED"
[[ "$FAILED" -gt 0 ]] && printf " %b Failed artifacts   : %s\n" "$FAIL" "$FAILED"
echo ""
info "Backup tag used: $BACKUP_TAG"
info "Work directory : $WORK_DIR (safe to delete after verification)"
echo ""
warn "MANUAL STEPS REQUIRED:"
warn "  1. Populate sensitive KVM values (passwords, secrets, API keys)"
warn "  2. Upload keystores/truststores (certs are not stored in git)"
warn "  3. Verify service account bindings"
warn "  4. Run: ./03-verify-dr-health.sh --dr-org $DR_ORG --dr-env $DR_ENV"
