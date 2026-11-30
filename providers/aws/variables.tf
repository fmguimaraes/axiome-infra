variable "environment" {
  description = "Deployment environment (dev, staging, production)"
  type        = string
  validation {
    condition     = contains(["dev", "staging", "production"], var.environment)
    error_message = "Environment must be one of: dev, staging, production."
  }
}

variable "project_name" {
  description = "Project name used for resource naming"
  type        = string
  default     = "axiome"
}

variable "aws_region" {
  description = "AWS region for compute, storage, and registry"
  type        = string
  default     = "eu-west-3"
}

variable "tenants" {
  description = <<-EOT
    Tenants to provision with modules/tenant (FR18/FR19 · AC9): per-tenant CMK,
    bucket, database on the shared RDS instance, IAM role, and the Tenant Registry
    row (Design A). Each object:
      tenant_id       — Tenant Registry tenant_id (FR2), lowercase alnum/hyphen.
      data_plane      — REQUIRED, "dedicated" | "shared": whether the registry row
                        publishes the data-plane pointers (the per-tenant cutover
                        switch — see modules/tenant variable `data_plane`). A tenant
                        live on the shared data-plane DB today (MIPP) is declared
                        "shared" until its carve-out flips it.
      organization_id — owner-of-record org (control-plane FK, FR24); "" = tenant_id.
      display_name    — registry display name; "" = tenant_id.
      contract_ref    — FR18 contract reference; "" = null.
      residency       — region (NFR1); "" = provider region. A different region is
                        refused (needs a regional instance, §9.4).
    Default empty: no tenant is provisioned until a reviewed tfvars change adds one
    (the merge is the consent gate, §13.7). The MIPP pilot tenant is
    `f371ce3f-86ca-40de-9242-5b2aeed7d068`.
  EOT
  type = list(object({
    tenant_id       = string
    data_plane      = string
    organization_id = optional(string, "")
    display_name    = optional(string, "")
    contract_ref    = optional(string, "")
    residency       = optional(string, "")
  }))
  default = []

  validation {
    condition     = alltrue([for t in var.tenants : contains(["dedicated", "shared"], t.data_plane)])
    error_message = "Every tenant's data_plane must be \"dedicated\" or \"shared\"."
  }
  validation {
    condition     = length(var.tenants) == length(distinct([for t in var.tenants : t.tenant_id]))
    error_message = "tenant_id values in var.tenants must be unique."
  }
}

variable "dedicated_cell_tenant" {
  description = <<-EOT
    AT MOST ONE tenant in this environment provisioned onto its OWN dedicated RDS
    instance (Design B, FR19/AC3) instead of a database on the shared instance
    (Design A — var.tenants / modules/tenant, the default path for every other
    tenant). Optional / as-needed (epic AXI-1293 Phase 3): this is a dedicated
    Terraform TARGET on top of the existing tenant module, not a re-architecture of
    it — modules/tenant is reused unchanged, re-pointed at
    module.tenant_dedicated_cell_rds instead of the shared instance.

    null (default) = no dedicated cell in this environment (non-disruption, NFR6).

      tenant_id              — Tenant Registry tenant_id (FR2); must NOT also
                                appear in var.tenants (a tenant is provisioned by
                                exactly one target).
      organization_id        — owner-of-record org (FR24); "" = tenant_id.
      display_name           — registry display name; "" = tenant_id.
      contract_ref           — FR18 contract reference; "" = null.
      residency              — region (NFR1); "" = provider region.
      instance_class         — dedicated instance sizing; default db.t3.micro
                                (independent of var.rds_instance_class — a cell
                                serves one tenant's load, usually smaller).
      allocated_storage / max_allocated_storage — GiB, default 20 / 100.
      multi_az               — default false.
      backup_retention_days  — default 7.

    Terraform requires a STATICALLY declared provider alias per RDS instance, so a
    SECOND simultaneous dedicated cell in the same environment needs a second,
    explicitly duplicated `module.tenant_dedicated_cell_rds`/`provider "postgresql"
    { alias = ... }`/`module.tenant_dedicated_cell` block set in main.tf under a new
    local name — not a loop over a list. That is a deliberate, reviewable
    consequence of "as-needed", not a TODO (docs/tenant-provisioning.md § Design B).
  EOT
  type = object({
    tenant_id             = string
    organization_id       = optional(string, "")
    display_name          = optional(string, "")
    contract_ref          = optional(string, "")
    residency             = optional(string, "")
    instance_class        = optional(string, "db.t3.micro")
    allocated_storage     = optional(number, 20)
    max_allocated_storage = optional(number, 100)
    multi_az              = optional(bool, false)
    backup_retention_days = optional(number, 7)
  })
  default  = null
  nullable = true

  # NOTE: the "tenant_id must not also appear in var.tenants" check is NOT a
  # `validation` block here — a validation condition referencing a DIFFERENT
  # variable (var.tenants) requires Terraform >= 1.9, but this environment is
  # pinned to Terraform 1.7 (terraform-ci.yml / terraform-cd.yml / scripts/
  # deploy.sh TF_VERSION), where `terraform validate` fails outright with
  # "Invalid reference in variable validation ... can only refer to the
  # variable itself". The cross-variable check instead lives as a
  # `precondition` on terraform_data.dedicated_cell_preconditions below (same
  # pattern as its other Design-B guards, which are likewise allowed to
  # reference other variables) — see UT-INFRA-130809.
}

variable "tenant_kms_key_arns" {
  description = <<-EOT
    DEPRECATED (AXI-1301) — kept declared only so an old tfvars/TF_VAR does not
    break `terraform plan` with an "undeclared variable" error; it must stay empty.
    AXI-1297's per-tenant CMK REFERENCE seam is superseded: modules/tenant now
    CREATES each tenant's own CMK (FR18, Phase 1 debt #2) and there is no
    shared-CMK fallback for a provisioned tenant any more. A non-empty value is
    refused rather than silently ignored.
  EOT
  type        = map(string)
  default     = {}

  validation {
    condition     = length(var.tenant_kms_key_arns) == 0
    error_message = "tenant_kms_key_arns is no longer supported: modules/tenant creates each tenant's own CMK (AXI-1301, FR18). Remove the value."
  }
}

variable "control_plane_registry_url" {
  description = <<-EOT
    Base URL of the control plane's provisioner API that modules/tenant upserts the
    Tenant Registry row through (Design A, FR19) — e.g. an SSM port-forward to the
    control-plane service (it is not internet-exposed). Required only when
    var.tenants is non-empty (plan-time precondition). Contract:
    docs/tenant-provisioning.md § Control-plane contract.
  EOT
  type        = string
  default     = ""
}

variable "control_plane_provisioner_token" {
  description = "Bearer credential for the control plane's provisioner API (registry upsert only). Supply as TF_VAR_control_plane_provisioner_token at apply time; never commit it. Required only when var.tenants is non-empty."
  type        = string
  default     = ""
  sensitive   = true
}

variable "tenant_db_admin_host" {
  description = "Override host the postgresql provider uses to reach the SHARED RDS instance for tenant database provisioning (e.g. 127.0.0.1 behind an SSM port-forward). Empty = the RDS private endpoint. Only used when var.tenants is non-empty."
  type        = string
  default     = ""
}

variable "tenant_db_admin_port" {
  description = "Override port for tenant_db_admin_host (e.g. the local end of an SSM port-forward). 0 = the RDS port."
  type        = number
  default     = 0
}

variable "dedicated_cell_db_admin_host" {
  description = <<-EOT
    Override host the `postgresql.dedicated_cell` provider alias uses to reach
    the DEDICATED-CELL RDS instance for tenant database/role provisioning
    (e.g. 127.0.0.1 behind an SSM port-forward) — the Design-B equivalent of
    `var.tenant_db_admin_host`. Empty = the dedicated instance's private
    endpoint directly. REQUIRED (non-empty) for any apply run from outside the
    VPC: the dedicated instance is in the private data-tier subnets like the
    shared one, so without a tunnel the dedicated RDS instance would be
    created (it has `prevent_destroy` — hard to clean up) and the apply would
    then fail provisioning the tenant database/roles, leaving a
    half-provisioned cell. See docs/tenant-provisioning.md § Design B.
    Only used when var.dedicated_cell_tenant is non-null.
  EOT
  type        = string
  default     = ""
}

variable "dedicated_cell_db_admin_port" {
  description = "Override port for dedicated_cell_db_admin_host (e.g. the local end of an SSM port-forward). 0 = the dedicated instance's own port."
  type        = number
  default     = 0
}

variable "shared_state_bucket" {
  description = "S3 bucket holding the dedicated shared/account-level Terraform state (ECR, etc. — see ../shared). Read-only from here via terraform_remote_state; no per-environment root ever creates these resources (FR8/AC8)."
  type        = string
  default     = "axiome-shared-tfstate"
}

variable "shared_state_key" {
  description = "State object key within shared_state_bucket."
  type        = string
  default     = "infrastructure/terraform.tfstate"
}

variable "shared_state_region" {
  description = "Region of shared_state_bucket."
  type        = string
  default     = "eu-west-3"
}

variable "domain" {
  description = "Base domain for the platform (e.g., axiome.example.com). Required for Route 53 records and Caddy TLS."
  type        = string
}

variable "subdomain" {
  description = "Environment subdomain prefix. dev -> dev.<domain>, prod -> <domain>"
  type        = string
}

variable "use_route53" {
  description = "If true, manage the env A record in a pre-existing Route 53 hosted zone for var.domain. If false (default), DNS is configured manually at the domain registrar (e.g., Microsoft 365) — Terraform only provisions the Lightsail static IP and exposes it via the lightsail_static_ip output."
  type        = bool
  default     = false
}

# ---------------- Lightsail compute ----------------

variable "lightsail_blueprint_id" {
  description = "Lightsail OS image. ubuntu_22_04 supports docker via cloud-init."
  type        = string
  default     = "ubuntu_22_04"
}

variable "lightsail_bundle_id" {
  description = "Lightsail bundle (sizing). nano_3_0=$5, micro_3_0=$10, small_3_0=$20 (x86), or arm equivalents (small_arm_3_0=$12 with 4GB)."
  type        = string
  default     = "small_arm_3_0"
}

variable "lightsail_availability_zone" {
  description = "Lightsail AZ within the region (e.g., eu-west-3a)."
  type        = string
  default     = "eu-west-3a"
}

variable "lightsail_key_pair_name" {
  description = "Lightsail keypair name to authorize on the VM. Must already exist in the same region. Set null to use Lightsail's built-in default key (fragile — drifts when rotated in console)."
  type        = string
  default     = null
  nullable    = true
}

# ---------------- Neon (Postgres) ----------------

variable "neon_project_region_id" {
  description = "Neon region. EU options: aws-eu-central-1 (Frankfurt), aws-eu-west-2 (London)."
  type        = string
  default     = "aws-eu-central-1"
}

variable "neon_compute_min_cu" {
  description = "Neon minimum compute units (free tier = 0.25)."
  type        = number
  default     = 0.25
}

variable "neon_compute_max_cu" {
  description = "Neon maximum compute units."
  type        = number
  default     = 0.25
}

variable "neon_autosuspend_seconds" {
  description = "Idle seconds before Neon autosuspends. Set null on Free tier (the API rejects any value). 0 = never suspend (paid plans only)."
  type        = number
  default     = null
  nullable    = true
}

variable "neon_history_retention_seconds" {
  description = "PITR / branch history retention. Free tier max is 21600 (6h). Launch up to 7d, Scale up to 30d."
  type        = number
  default     = 21600
}

# ---------------- Application image tags ----------------

variable "backend_image_tag" {
  description = "Docker image tag for backend"
  type        = string
  default     = "latest"
}

variable "biocompute_image_tag" {
  description = "Docker image tag for biocompute"
  type        = string
  default     = "latest"
}

variable "frontend_image_tag" {
  description = "Docker image tag for frontend"
  type        = string
  default     = "latest"
}

# ---------------- Edge (CloudFront + ACM) ----------------

variable "use_cloudfront_edge" {
  description = <<-EOT
    When true, provision an ACM cert (us-east-1) and CloudFront distribution
    in front of the Lightsail VM, and switch Caddy on the VM to plain HTTP on
    port 80. Decouples TLS from the VM lifecycle so destroy/create of the
    Lightsail instance no longer disturbs certs (avoids today's Let's Encrypt
    rate-limit incident where ~5 recreates burned the 5/168h limit).

    DNS isn't terraform-managed (Microsoft 365), so two manual records at the
    registrar are required: an ACM validation CNAME and a final CNAME from
    var.fqdn -> the cloudfront_domain_name output.

    Default false so existing envs keep their current Caddy-LE flow.
  EOT
  type        = bool
  default     = false
}

variable "import_acm_cert_arn" {
  description = <<-EOT
    Optional ARN of a pre-existing ACM cert (us-east-1) to adopt into state
    instead of creating a new one. Set this when an operator already issued
    a cert via `aws acm request-certificate` and you want terraform to take
    ownership on the next apply. Leave null to let terraform create the cert
    itself. Only honored when use_cloudfront_edge = true.
  EOT
  type        = string
  default     = null
  nullable    = true
}

# ---------------- Image tag delivery ----------------

variable "use_ssm_image_tags" {
  description = <<-EOT
    When true, image tags are stored in SSM Parameter Store and the deploy
    workflow updates them out-of-band (no terraform involvement, no VM
    recreate). When false (default), tags are templated into cloud-init
    user_data and a bump forces a destroy/create of the Lightsail instance.

    Recommended: set to true in dev (auto-deploy path), keep false for
    staging/production until you've migrated their deploy plumbing.
  EOT
  type        = bool
  default     = false
}

# ---------------- Tags ----------------

variable "common_tags" {
  description = "Tags applied to all taggable AWS resources"
  type        = map(string)
  default     = {}
}

# ---------------- HDS data stack (FR1/FR2/NFR7) — parallel stand-up ----------------

variable "use_hds_data_stack" {
  description = <<-EOT
    When true, provision the HDS-architecture data stack (VPC + 3-tier security
    groups + RDS Postgres, CMK-encrypted) ALONGSIDE the current Lightsail/Neon
    stack (strangler pattern — Feature MIPP-Hosting-Environment.md). Default false
    so apply does not disturb the live deployment until cutover (S13 / AXI-963).
  EOT
  type        = bool
  default     = false
}

variable "vpc_cidr" {
  type    = string
  default = "10.20.0.0/16"
}

variable "rds_instance_class" {
  type    = string
  default = "db.t3.micro"
}

variable "rds_allocated_storage" {
  type    = number
  default = 20
}

variable "rds_multi_az" {
  type    = bool
  default = false
}

variable "rds_backup_retention_days" {
  description = "RDS automated-backup / PITR retention in days (FR1/NFR1). 0 disables backups — never set to 0 in production."
  type        = number
  default     = 7
}

variable "redis_snapshot_retention_days" {
  description = "ElastiCache automated daily snapshot retention in days (FR1/NFR1). 0 disables backups."
  type        = number
  default     = 7
}

variable "use_ec2_compute" {
  description = "When true (requires use_hds_data_stack), run the app stack on EC2 in the VPC instead of Lightsail (FR1). Exposes an Elastic IP for the Microsoft 365 DNS record. Default false."
  type        = bool
  default     = false
}

variable "ec2_instance_type" {
  type    = string
  default = "t3.medium"
}

variable "redis_num_cache_clusters" {
  description = "ElastiCache node count. 1 = single node (pilot default, cheapest). 2+ = Multi-AZ failover for higher availability."
  type        = number
  default     = 1
}

variable "use_legacy_stack" {
  description = <<-EOT
    Keep the legacy Lightsail compute. Default true. Set false in the final cutover
    step (after the EC2/RDS/ElastiCache stack is live, data migrated with verified
    parity, DNS cut over, and sign-off recorded) to destroy Lightsail declaratively.
    Decommissioning Neon rides with the secrets rewire (its connection string feeds
    the secrets module) — see providers/RUNBOOK.md.
  EOT
  type        = bool
  default     = true
}

variable "mailjet_api_key" {
  description = "Mailjet API key for transactional email. Sourced from the MAILJET_API_KEY GitHub secret via TF_VAR_mailjet_api_key. Empty = email sending disabled."
  type        = string
  default     = ""
  sensitive   = true
}

variable "mailjet_secret_key" {
  description = "Mailjet secret key, paired with mailjet_api_key. Sourced from the MAILJET_SECRET_KEY GitHub secret via TF_VAR_mailjet_secret_key."
  type        = string
  default     = ""
  sensitive   = true
}

variable "guided_analysis_anthropic_api_key" {
  description = "Anthropic API key for the guided-analysis LLM planner (FR35). Sourced from the GUIDED_ANALYSIS_ANTHROPIC_API_KEY GitHub secret via TF_VAR_guided_analysis_anthropic_api_key; published to SSM as GUIDED_ANALYSIS_ANTHROPIC_API_KEY (SecureString) only when non-empty. Empty = the LLM planner arm stays unconfigured in production."
  type        = string
  default     = ""
  sensitive   = true
}

# ---------------- Alerting (FR12 / AC12) ----------------

variable "alert_email" {
  description = "Email address subscribed to the operational-alarms SNS topic(s). Sourced from a per-env GitHub secret via TF_VAR_alert_email (never hard-coded in tfvars). Empty = no email subscription — the SNS topic still exists and can be subscribed to another protocol (Slack/PagerDuty/Opsgenie) after apply."
  type        = string
  default     = ""
}

variable "alert_disk_threshold_percent" {
  description = "EC2 root-volume disk_used_percent threshold that pages on-call (FR12)."
  type        = number
  default     = 85
}
