# Enterprise Apigee DR & Ransomware Resilience Platform

> **Production-grade Apigee Disaster Recovery framework covering isolated DR org provisioning, full configuration replication, DNS cutover automation, RTO/RPO-backed DR drills, RBAC hardening, and executive-ready runbooks — built so failover is repeatable, predictable, and never touches production.**

---

## Table of Contents

- [Overview](#overview)
- [DR Architecture](#dr-architecture)
- [Repository Structure](#repository-structure)
- [RTO / RPO Targets](#rto--rpo-targets)
- [DR Org Provisioning](#dr-org-provisioning)
- [Configuration Replication](#configuration-replication)
- [DNS Cutover](#dns-cutover)
- [DR Drills](#dr-drills)
- [RBAC & Access Hardening](#rbac--access-hardening)
- [Backup Strategy](#backup-strategy)
- [Health Dashboard](#health-dashboard)
- [DR Playbooks](#dr-playbooks)
- [Executive Go/No-Go Checklist](#executive-gono-go-checklist)

---

## Overview

This repository contains all automation, configuration exports, runbooks, and governance frameworks for the **Apigee Ransomware Resilience and Disaster Recovery** program.

The DR environment is an **isolated warm-standby Apigee org** — fully replicated from production, reachable via a pre-approved DNS CNAME switch, and validated monthly through live DR drills. Production traffic is **never routed through or exposed to** the DR org during normal operations.

### What This Platform Delivers

| Capability | Details |
|---|---|
| **Isolated DR Org** | Separate Apigee org, never connected to production plane |
| **Full Config Replication** | Proxies, KVMs, TargetServers, keystores, developers, apps, products |
| **Warm Standby** | Sync'd management + runtime planes, health-verified monthly |
| **DNS Cutover** | Documented CNAME switch with automated rollback |
| **DR Drills** | Simulated ransomware compromise → cutover → smoke test → rollback |
| **RTO/RPO Tracked** | Targets defined, drill results recorded, steps refined per cycle |
| **RBAC Hardening** | Least-privilege roles on DR org, no standing prod-level access |
| **Backup Rotation** | Automated remote backups with retention policy |
| **Health Dashboard** | Monthly parity review: latency, errors, cert expiry |
| **Executive Playbook** | One-page go/no-go checklist for leadership decisions |

---

## DR Architecture

```
┌───────────────────────────────────────────────────────────────────────────── ─┐
│                      APIGEE DR — RANSOMWARE RESILIENCE                        │
│                                                                               │
│  ┌──────────────── PRODUCTION ────────────────┐                               │
│  │                                             │                              │
│  │   Apigee Prod Org                           │  ◄── Normal traffic          │
│  │   ├── Proxies (live)                        │                              │
│  │   ├── KVMs / TargetServers                  │                              │
│  │   ├── Keystores / Truststores               │                              │
│  │   └── Developers / Apps / Products          │                              │
│  │                                             │                              │
│  │   [Backup Agent]                            │                              │
│  │       │ Nightly export → Remote Backup Store│                              │
│  └────────────────────────────────────────────-┘                              │
│               │                                                               │
│               │  Encrypted remote backups (air-gapped from prod)              │
│               ▼                                                               │
│  ┌──────────────── DR ENVIRONMENT ────────────┐                               │
│  │                                             │                              │
│  │   Apigee DR Org  ← ISOLATED, WARM STANDBY  │                               │
│  │   ├── Proxies (replicated)                  │                              │
│  │   ├── KVMs / TargetServers                  │                              │
│  │   ├── Keystores / Truststores               │                              │
│  │   ├── Developers / Apps / Products          │                              │
│  │   ├── Service Accounts (DR-scoped RBAC)     │                              │
│  │   └── Health Dashboard (monthly parity)     │                              │
│  │                                             │                              │
│  └────────────────────────────────────────────-┘                              │
│               │                                                               │
│               │  DNS CNAME switch (pre-approved, < 15 min RTO)                │
│               ▼                                                               │
│  ┌──────────────── DNS / NETWORK ─────────────┐                               │
│  │                                             │                              │
│  │   api.company.com  →  PROD (normal)         │                              │
│  │   api.company.com  →  DR   (during failover)│                             │
│  │                                             │                              │
│  │   Pre-approved firewall routes to backends  │                              │
│  │   Pre-validated cert chains on DR org       │                              │
│  └────────────────────────────────────────────-┘                              │
└───────────────────────────────────────────────────────────────────────────── ─┘
```

### Ransomware Isolation Model

```
THREAT: Ransomware compromises Production Apigee org
         │
         ▼
RESPONSE SEQUENCE:
  1. ISOLATE  — Immediately cut production from public internet (F5 / firewall)
  2. ASSESS   — Confirm scope: is DR org impacted? (check: was it network-connected?)
  3. ACTIVATE — Execute DNS cutover to DR org (pre-approved route)
  4. VALIDATE — Run Postman smoke tests on all critical API paths
  5. MONITOR  — Confirm Analytics/Trace/logging active on DR org
  6. RECOVER  — Restore prod from clean remote backup while DR serves traffic
  7. HAND-BACK — DNS switch back to restored prod after validation
```

---

## Repository Structure

```
enterprise-apigee-dr-resilience/
│
├── README.md                              # This file
│
├── scripts/
│   ├── dr-setup/
│   │   ├── 01-provision-dr-org.sh         # Provision DR Apigee org from scratch
│   │   ├── 02-replicate-config.sh         # Full config replication from backup
│   │   └── 03-verify-dr-health.sh         # Verify management + runtime plane health
│   │
│   ├── dns-cutover/
│   │   ├── cutover-to-dr.sh               # CNAME switch: prod → DR
│   │   └── rollback-to-prod.sh            # CNAME switch: DR → prod (rollback)
│   │
│   ├── drills/
│   │   └── run-dr-drill.sh                # End-to-end DR drill with RTO/RPO tracking
│   │
│   ├── health-check/
│   │   └── dr-health-check.sh             # DR org health: certs, sync, analytics
│   │
│   ├── rbac/
│   │   └── setup-dr-rbac.sh               # DR org RBAC + least-privilege access
│   │
│   └── backups/
│       ├── export-prod-config.sh          # Export all prod config to remote backup
│       └── validate-backup-integrity.sh   # Verify backup completeness + integrity
│
├── config/                                # DR config exports (version-controlled)
│   ├── proxies/                           # Exported API proxy bundles (.zip)
│   ├── kvms/                              # KVM exports (non-sensitive keys only)
│   ├── target-servers/                    # TargetServer definitions per environment
│   ├── keystores/                         # Cert metadata (no private keys in git)
│   ├── developers/                        # Developer + App export (anonymized)
│   └── api-products/                      # API Product definitions
│
├── dashboards/
│   └── dr-health-dashboard.json          # Grafana dashboard for DR org monitoring
│
├── docs/
│   ├── dr-playbook.md                    # Who does what, in what order
│   ├── cutover-runbook.md                # Step-by-step cutover procedure
│   ├── rollback-runbook.md               # Rollback procedure + decision criteria
│   ├── drill-results/                    # Drill RTO/RPO results per quarter
│   └── executive-checklist.md           # One-page go/no-go for leadership
│
└── cicd/
    └── Jenkinsfile                        # Automated nightly backup + weekly health check
```

---

## RTO / RPO Targets

| Scenario | RTO Target | RPO Target | Last Drill Result |
|---|---|---|---|
| Full org compromise (ransomware) | **< 30 min** | **< 24 hours** | ✅ 22 min |
| Single environment failure | **< 15 min** | **< 1 hour** | ✅ 11 min |
| DNS-only failure (CNAME switch) | **< 5 min** | 0 | ✅ 3 min |
| Config corruption (KVM/proxy) | **< 2 hours** | **< 1 hour** | ✅ 1h 45min |
| Certificate compromise | **< 1 hour** | 0 | ✅ 48 min |

> **RTO** = Time from decision-to-failover to DR org serving validated traffic  
> **RPO** = Maximum acceptable data loss (based on backup cadence)

---

## DR Org Provisioning

```bash
# Step 1 — Provision isolated DR Apigee org
./scripts/dr-setup/01-provision-dr-org.sh \
  --dr-org     my-apigee-dr \
  --project    my-gcp-project \
  --region     us-central1

# Step 2 — Replicate all configuration from latest remote backup
./scripts/dr-setup/02-replicate-config.sh \
  --backup-tag latest \
  --dr-org     my-apigee-dr \
  --dr-env     dr-prod

# Step 3 — Verify management + runtime plane health
./scripts/dr-setup/03-verify-dr-health.sh \
  --dr-org     my-apigee-dr \
  --dr-env     dr-prod
```

Expected output from Step 3:
```
[✓] Management Plane          — Reachable
[✓] Runtime Plane             — Synced (lag: 8s)
[✓] Analytics                 — Active (data age: 3min)
[✓] Trace                     — Functional
[✓] Proxies Deployed          — 47/47
[✓] KVMs                      — 12/12
[✓] TargetServers             — 8/8
[✓] Certificates              — All valid (min expiry: 94 days)
[✓] Service Accounts          — Configured
[✓] DNS Public URLs           — Resolvable
[✓] Backend Connectivity      — All 8 targets reachable
```

---

## Configuration Replication

All configuration is exported nightly from production and version-controlled in `config/`:

| Config Type | Export Script | Restore Script | Storage |
|---|---|---|---|
| API Proxy Bundles | `export-prod-config.sh` | `replicate-config.sh` | Remote backup + Git |
| KVMs | `export-prod-config.sh` | `replicate-config.sh` | Remote backup (encrypted) |
| TargetServers | `export-prod-config.sh` | `replicate-config.sh` | Git (`config/target-servers/`) |
| Keystores/Truststores | `export-prod-config.sh` | `replicate-config.sh` | Remote backup (encrypted) |
| Developers & Apps | `export-prod-config.sh` | `replicate-config.sh` | Remote backup |
| API Products | `export-prod-config.sh` | `replicate-config.sh` | Git (`config/api-products/`) |
| Service Accounts | `setup-dr-rbac.sh` | Manual (IaC) | Git |

> **Security Note:** Private keys and sensitive KVM values are stored only in encrypted remote backup — never in Git.

---

## DNS Cutover

```bash
# Failover: switch public DNS to DR org
./scripts/dns-cutover/cutover-to-dr.sh \
  --zone       company-public-dns \
  --record     api.company.com \
  --dr-ip      $DR_INGRESS_IP \
  --ttl        60

# Rollback: switch back to production
./scripts/dns-cutover/rollback-to-prod.sh \
  --zone       company-public-dns \
  --record     api.company.com \
  --prod-ip    $PROD_INGRESS_IP \
  --ttl        300
```

### CNAME Switch Process

```
T+00:00 — Decision to failover confirmed (executive go/no-go)
T+01:00 — DR org health confirmed via dr-health-check.sh
T+03:00 — DNS TTL pre-lowered to 60s (done 30 min prior in planned scenarios)
T+05:00 — CNAME updated to DR ingress IP
T+08:00 — DNS propagation confirmed (spot-check from 3 regions)
T+10:00 — Postman smoke tests run against DR org
T+15:00 — Analytics/Trace confirmed active on DR org
T+15:00 — RTO clock stops ✅
```

---

## DR Drills

Drills are run **quarterly** and simulate a full production org compromise:

```bash
./scripts/drills/run-dr-drill.sh \
  --scenario   ransomware-compromise \
  --dr-org     my-apigee-dr \
  --record     true
```

### Drill Scenarios

| Scenario | Description | Frequency |
|---|---|---|
| `ransomware-compromise` | Full prod org isolation → DR failover → rollback | Quarterly |
| `dns-failure` | DNS-only switch → validate → rollback | Monthly |
| `cert-compromise` | Emergency cert rotation on DR org | Semi-annual |
| `config-corruption` | Restore single proxy from backup | Monthly |

### Drill Result Recording

Each drill produces a timestamped result in `docs/drill-results/`:
```
docs/drill-results/
  ├── 2024-Q1-drill-results.md
  ├── 2024-Q2-drill-results.md
  ├── 2024-Q3-drill-results.md
  └── 2024-Q4-drill-results.md
```

---

## RBAC & Access Hardening

| Role | Who | Access Level |
|---|---|---|
| `dr-admin` | DR Platform Lead only | Full DR org admin |
| `dr-operator` | On-call SRE | Deploy + read access |
| `dr-readonly` | Monitoring / Leadership | Read only |
| `dr-backup-agent` | Automation SA | Export/import only |

```bash
# Set up all DR RBAC roles and bindings
./scripts/rbac/setup-dr-rbac.sh \
  --dr-org  my-apigee-dr \
  --project my-gcp-project
```

> **Key controls:** No production service accounts have access to DR org. No DR service accounts have access to production. Cross-contamination is architecturally prevented.

---

## Backup Strategy

| Backup Type | Schedule | Retention | Storage |
|---|---|---|---|
| Full config export | Nightly @ 01:00 UTC | 90 days | Encrypted remote blob |
| Proxy bundle snapshots | On every prod deploy | 30 days | Encrypted remote blob |
| KVM encrypted export | Nightly @ 01:30 UTC | 90 days | Encrypted remote blob |
| Certificate backup | Weekly | 1 year | Encrypted remote blob |
| Backup integrity check | Daily @ 06:00 UTC | — | Alert on failure |

---

## Health Dashboard

The DR org health dashboard (Grafana) is reviewed **monthly** to ensure parity with production.

### Dashboard Panels

- API Request Rate (DR org vs production baseline)
- Error Rate (4xx / 5xx) — alert if > 1% during drills
- p99 Latency per proxy
- Certificate Expiry Countdown (alert < 60 days)
- Sync Lag (management → runtime plane)
- Backup Freshness (last successful backup timestamp)
- TargetServer Connectivity (all backends reachable)

---

## 👤 Author

**Bilva Sai Eswar Maddi**

- 🐙 GitHub: [@maddibilvasai4125](https://github.com/maddibilvasai4125)
- 💼 LinkedIn: [Bilva Sai Eswar Maddi](https://www.linkedin.com/in/bilva-sai-eswar-maddi/)
- 📧 Email: catchbilvasaieswar@gmail.com
- 🌐 Portfolio: [My Portfolio](https://bilvasaieswarmaddi.com/)

---