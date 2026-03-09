# DR Activation Playbook — Who Does What, In What Order

> **Audience:** On-call SRE, Incident Commander, Network/Security  
> **Last Updated:** 2024-11-01

---

## Roles & Responsibilities

| Role | Person | Responsibilities During DR |
|---|---|---|
| **Incident Commander** | On-call manager | Go/No-Go decisions, stakeholder comms |
| **SRE Lead** | Senior SRE on-call | Executes all DR scripts, validates health |
| **SRE Support** | Secondary SRE | Monitors Analytics/Trace, runs smoke tests |
| **Network Team** | Network on-call | Confirms firewall routes, F5 config |
| **Security Team** | Security on-call | Confirms DR org is clean, clears prod return |
| **Comms Lead** | Eng Manager | Updates stakeholders, writes status updates |

---

## Activation Timeline

### T+00 — Incident Declared

**Incident Commander:**
- Declare incident in ticketing system
- Stand up war room (Zoom/Teams bridge)
- Page all role holders

**SRE Lead:**
```bash
# Immediate: check if DR org is accessible and clean
./scripts/dr-setup/03-verify-dr-health.sh --dr-org $DR_ORG --dr-env dr-prod
```

---

### T+05 — Scope Assessment

**Security Team:**
- Confirm scope: is ransomware/compromise contained to production?
- Confirm DR org has NO network connection to compromised systems
- Issue explicit clearance for DR activation

**Network Team:**
- Confirm firewall rules allowing DR org to reach all backends are active
- Confirm F5 or LB can route to DR ingress IP

---

### T+10 — Go/No-Go

**Incident Commander:**
- Collect go/no-go from: SRE Lead, Security, Network, Eng Manager
- If unanimous GO → authorize activation
- Complete `docs/executive-checklist.md`

---

### T+12 — DNS Cutover

**SRE Lead:**
```bash
./scripts/dns-cutover/cutover-to-dr.sh \
  --zone    company-public-dns \
  --record  api.company.com \
  --dr-ip   $DR_INGRESS_IP \
  --ttl     60
```

**SRE Support:**
- Monitor DNS propagation: `watch -n 5 "dig +short api.company.com"`

---

### T+15 — Smoke Tests

**SRE Support:**
- Run Postman collection: `DR-Org-Smoke-Tests`
- Validate all critical API paths return 2xx
- Confirm response payloads are correct (not empty/error bodies)

**SRE Lead:**
- Verify Analytics is receiving data on DR org
- Verify Trace is functional (trigger a test request and check trace)

---

### T+20 — Declare DR Live

**Incident Commander:**
- Announce to all stakeholders: DR org is serving traffic
- Record actual RTO: _______________
- Open production recovery workstream in parallel

**Comms Lead:**
- Post status update to customer-facing status page (if public)
- Notify internal teams: product, support, sales

---

## Production Recovery (Parallel Workstream)

While DR org serves traffic, SRE recovers production:

```
□  Isolate compromised production systems (Network team)
□  Image / rebuild compromised infrastructure
□  Restore Apigee org from clean backup:
       ./scripts/dr-setup/02-replicate-config.sh --backup-tag <last-clean-tag> --dr-org $PROD_ORG
□  Security team scans restored prod for indicators of compromise
□  Run full production health check
□  Load test production with synthetic traffic before cut-back
```

---

## Rollback to Production

**Only after Security sign-off:**

```bash
./scripts/dns-cutover/rollback-to-prod.sh \
  --prod-ip  $PROD_INGRESS_IP \
  --zone     company-public-dns \
  --record   api.company.com
```

---

## Post-Incident Actions (Within 48 Hours)

```
□  Incident ticket updated with full timeline
□  RTO/RPO actuals recorded in docs/drill-results/
□  Post-incident review scheduled (within 1 week)
□  Playbook updated if any steps were unclear or slow
□  DR org re-synced from latest prod backup
□  Network/Security pre-approvals re-confirmed for next activation
```
