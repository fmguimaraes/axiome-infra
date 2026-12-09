# Third-party services

Every external service Axiome depends on, where it is used, and what data it sees.
Inventory taken from code and Terraform on 2026-12-09. Update this file whenever a
service is added or retired.

## Platform and infrastructure

| Service | Used for | Where in code | Customer data? |
|---|---|---|---|
| **AWS** | All platform hosting: EC2/Lightsail, RDS Postgres, ElastiCache, S3, KMS, Secrets Manager, CloudFront + ACM, ECR (region `eu-west-3`) | `providers/aws/` | Yes, all of it |
| **Anthropic (Claude API)** | LLM calls in guided analysis | `axiome-back/apps/organization-service/src/guided-analysis/provider/anthropic-client.ts` (`@anthropic-ai/sdk`) | Yes, prompt content |
| **Mailjet** | Transactional email | back + infra config | Recipient addresses, email content |
| **GitHub** | Source code, CI/CD (Actions), container registry (`ghcr.io`, claudebox image) | `.github/`, `claudebox/` | No |
| **Neon** | Hosted Postgres for the **legacy** stack only (`use_legacy_stack = true`); production uses RDS | `providers/aws/modules/database-neon/` | Only where the legacy stack still runs |
| **Hostinger** | Domain registrar + DNS for `axiomebio.com` (DNS managed manually; Route 53 not used); hosts the marketing site | `providers/aws/README.md` §0.4.1 | No |
| **Microsoft 365** | Business email, calendar, contact-form correspondence | — (listed in landing `trust.html`) | Contact-form messages |

## Internal tooling (not part of the customer platform)

| Service | Used for | Where in code |
|---|---|---|
| **Atlassian (Jira, Confluence)** | Project management, status beacons, validation reports | `scripts/jira/`, `scripts/status/beacon.py` |
| **Unpaywall, Europe PMC, Crossref, NCBI E-utilities** | Literature harvesting (open-access full text, metadata) | `axiome-tooling/article-harvester/`, `axiome-knowledge/tools/sources/` |
| **Hugging Face** | One-time download of the embedding model | `axiome-knowledge/tools/paperlib/setup_model.py` |
| **Bioconductor / CRAN** | R package downloads at image build time (limma/edgeR etc.) | bio-compute R image builds |

## Retired or not in use

Names that appear in the repo but are **not** live dependencies:

- **Scaleway, OVH** — retired / never-deployed provider code (`providers/scaleway/`, see [Providers](providers.md)).
- **MongoDB Atlas** — decommissioned; Mongo (event store) is a self-hosted container in-region.
- **Grafana** — self-hosted observability compose file only (`observability/`), no SaaS account.
- **Sentry, Stripe, OpenAI, PostHog, Datadog, Google Tag Manager** — false positives (substrings such as "QcStrip") or hermeticity/NFR tests asserting these services are *not* used.

## Open point

The landing page sub-processor list (`axiome-landing-page/trust.html`) names only AWS,
Hostinger and Microsoft 365. Anthropic receives platform data through the LLM calls and
should probably be added there.
