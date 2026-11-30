variable "naming_prefix" {
  description = "Environment naming prefix, e.g. axiome-production. Bucket, IAM role and KMS alias are named <naming_prefix>-tenant-<tenant_id>; secrets live under <naming_prefix>/tenant/<tenant_id>/."
  type        = string
}

variable "tenant_id" {
  description = <<-EOT
    Stable tenant identifier (the Tenant Registry `tenant_id`, FR2 — the natural
    key the registry row is upserted on). Used as the bucket/role/alias suffix and,
    with hyphens mapped to underscores, in the database and role names — so it must
    be lowercase letters, digits and hyphens only. The MIPP pilot tenant is org
    `f371ce3f-86ca-40de-9242-5b2aeed7d068` (D1 §A/FR4).
  EOT
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$", var.tenant_id))
    error_message = "tenant_id must be 3-63 lowercase alphanumeric/hyphen characters (S3 bucket-name safe)."
  }
}

variable "organization_id" {
  description = "Owner-of-record organization id for the registry row (FK in the control plane, FR24). Empty = tenant_id (today a tenant is its owner organization, e.g. MIPP)."
  type        = string
  default     = ""
}

variable "display_name" {
  description = "Registry display name. Empty = tenant_id."
  type        = string
  default     = ""
}

variable "contract_ref" {
  description = "FR18 contract reference recorded on the registry row (`contract_ref`). Empty = null."
  type        = string
  default     = ""
}

variable "data_plane" {
  description = <<-EOT
    Whether the registry row PUBLISHES this tenant's data-plane pointers
    (database_ref, bucket_ref, credential_ref, kms_key_ref) — the per-tenant
    cutover switch (NFR6 transition rule, FR17/FR21). No default: every tenant
    declaration states it explicitly and the merge of that line is the consent gate.

      "dedicated" — publish all four pointers. A NEW tenant (no data on the shared
                    data-plane DB) starts here; a migrated tenant is flipped here by
                    its cutover (AXI-1304) once count parity holds (FR22).
      "shared"    — publish none (all four null). The full data plane is still
                    provisioned and the row still exists, but the tenant keeps
                    routing to the current shared data-plane DB. Use this for a
                    tenant that is LIVE on the shared DB today (MIPP) until its
                    carve-out; flipping back to it is the one-step rollback.
  EOT
  type        = string

  validation {
    condition     = contains(["dedicated", "shared"], var.data_plane)
    error_message = "data_plane must be \"dedicated\" or \"shared\"."
  }
}

variable "database_host" {
  description = "Address of the SHARED RDS instance the tenant database lives on (topology §7.2/§9.1). Recorded in the registry database_ref and the credential secrets. Must be non-empty (the instance must exist)."
  type        = string
}

variable "database_port" {
  description = "Port of the shared RDS instance (recorded in the credential secrets)."
  type        = number
  default     = 5432
}

variable "kms_deletion_window_days" {
  description = "Waiting period before a scheduled deletion of the per-tenant CMK completes (7-30). Kept at the maximum by default: deleting the key crypto-shreds the tenant's bucket and secrets."
  type        = number
  default     = 30

  validation {
    condition     = var.kms_deletion_window_days >= 7 && var.kms_deletion_window_days <= 30
    error_message = "kms_deletion_window_days must be between 7 and 30."
  }
}

variable "assume_role_principal_arns" {
  description = <<-EOT
    Principal ARNs allowed to sts:AssumeRole the per-tenant role — the seam
    AXI-1299 (per-job, tenant-scoped STS credentials, FR12/FR13) plugs into: the
    compute/instance role assumes this role to obtain short-lived, tenant-scoped
    credentials for a job. Empty falls back to the account root, leaving the
    delegation to be governed by the caller's own IAM policy (still bounded — no
    principal can assume it without an explicit sts:AssumeRole grant).
  EOT
  type        = list(string)
  default     = []
}

variable "residency" {
  description = <<-EOT
    Tenant data-residency region (NFR1/AC1, FR18 `region`). Empty = the provider
    region (eu-west-3), which is what is recorded on the registry row. A residency
    that differs from the provider region is REFUSED by a precondition: it needs a
    regional RDS instance + provider (FR19/§9.4), which this module does not create.
  EOT
  type        = string
  default     = ""
}

variable "cors_allowed_origins" {
  description = "Browser origins allowed to PUT/GET this tenant's bucket via presigned URLs. Empty disables CORS (non-browser-facing envs)."
  type        = list(string)
  default     = []
}

variable "tags" {
  type    = map(string)
  default = {}
}
