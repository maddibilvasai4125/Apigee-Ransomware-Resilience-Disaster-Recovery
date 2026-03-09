# DR Activation — Executive Go/No-Go Checklist

> **One page. Laminated copy kept with on-call SRE.**  
> **Digital copy: `docs/executive-checklist.md`**

---

## Situation Assessment (Complete First)

| Question | Answer |
|---|---|
| Is this a confirmed incident (not a false alarm)? | YES / NO |
| Is production Apigee org inaccessible or compromised? | YES / NO |
| Is the DR org confirmed clean and isolated from the incident? | YES / NO |
| Has Security confirmed the DR org is NOT affected? | YES / NO |

> **If ANY answer is NO → Do not proceed. Re-assess.**

---

## Pre-Activation Checklist (SRE Lead)

```
□  DR org health check passed (03-verify-dr-health.sh)
□  All TargetServer backends reachable from DR org
□  Certificates on DR org are valid (> 30 days)
□  Firewall routes to backends confirmed active (Network team)
□  DNS TTL has been pre-lowered to 60s (or will be lowered now)
□  On-call team assembled: _________________ (names)
□  Stakeholders notified: Product / Engineering / Leadership
□  Change ticket raised: CHG-_______________
```

---

## GO / NO-GO Decision

| Stakeholder | Role | Decision | Signature / Slack ID |
|---|---|---|---|
| _________________ | Incident Commander | GO / NO-GO | |
| _________________ | SRE Lead | GO / NO-GO | |
| _________________ | Security | GO / NO-GO | |
| _________________ | Engineering Manager | GO / NO-GO | |

> **Decision is GO only if ALL stakeholders agree.**  
> **Time of decision: ___________________**

---

## Activation Sequence (Once GO is Confirmed)

```
T+00:00  SRE executes:  ./scripts/dns-cutover/cutover-to-dr.sh
T+05:00  DNS propagation confirmed (dig +short api.company.com)
T+08:00  Smoke tests run: Postman collection against DR org
T+10:00  Analytics/Trace confirmed active on DR org
T+12:00  Stakeholders notified: "DR org is live"
T+15:00  RTO clock stops — record actual time: ___________
```

---

## Rollback Criteria (When to Switch Back)

Switch back to production **only** when ALL of the following are true:

```
□  Security team confirms production is CLEAN and remediated
□  Production Apigee org health check passes
□  All production proxies re-deployed and smoke-tested
□  Change ticket updated with recovery confirmation
□  Executive sign-off received
```

**Rollback command:** `./scripts/dns-cutover/rollback-to-prod.sh`

---

## Emergency Contacts

| Role | Name | Contact |
|---|---|---|
| Incident Commander | _________________ | _________________ |
| SRE On-Call | _________________ | _________________ |
| Network Team | _________________ | _________________ |
| Security Team | _________________ | _________________ |
| Google Apigee Support | — | support.google.com |

---

## RTO/RPO Reference

| Target | Value |
|---|---|
| RTO (traffic on DR) | **< 30 minutes** |
| RPO (max data loss) | **< 24 hours** |
| Last drill RTO | **22 minutes** ✅ |

---

*Version: 2.0 | Last updated: 2024-11-01 | Owner: Platform Engineering*
