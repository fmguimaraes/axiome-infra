locals {
  naming_prefix = "${var.project_name}-${var.environment}"

  base_tags = merge(
    {
      Project     = var.project_name
      Environment = var.environment
      ManagedBy   = "terraform"
    },
    var.common_tags
  )

  fqdn = var.subdomain == "" ? var.domain : "${var.subdomain}.${var.domain}"
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = local.base_tags
  }
}

# CloudFront + ACM are global services that require us-east-1 for the cert
# (CloudFront only consumes ACM certs from us-east-1). Aliased provider used
# by the `edge` module; the rest of the stack stays in var.aws_region.
provider "aws" {
  alias  = "us_east_1"
  region = "us-east-1"

  default_tags {
    tags = local.base_tags
  }
}

provider "neon" {}

# ---------------- KMS (customer-managed key for data-at-rest) ----------------

module "kms" {
  source = "./modules/kms"

  naming_prefix = local.naming_prefix
  environment   = var.environment
  tags          = local.base_tags
}

# ---------------- Storage (S3) ----------------

module "storage" {
  source = "./modules/storage"

  naming_prefix        = local.naming_prefix
  environment          = var.environment
  kms_key_arn          = module.kms.key_arn
  cors_allowed_origins = ["https://${local.fqdn}"]
  tags                 = local.base_tags
}

# ---------------- Tenant provisioning (FR18/FR19 · AC9; FR7/FR10/FR11/NFR1/NFR2) ----------------
# One module instance per declared tenant (Factory over var.tenants): per-tenant
# CMK, bucket, database on the SHARED RDS instance (+ owner/app roles, credentials
# in Secrets Manager), least-privilege IAM role, and the Tenant Registry row as a
# Terraform resource written LAST in the same apply (Design A — no orphan
# data-plane window). See docs/tenant-provisioning.md for the design, the
# apply-in-staging checklist and the rollback/offboarding path.
#
# Default is an EMPTY tenant set: with var.tenants = [] this block plans zero
# resources and the postgresql/restapi providers below are never contacted, so the
# current production solution is unaffected (NFR6/AC15). A tenant is added by a
# reviewed, merged tfvars change — the merge is the consent gate (§13.7).
#
# AXI-1301 closes the AXI-1297 TODO(FR18): every provisioned tenant gets its OWN
# CMK by construction; the former `try(var.tenant_kms_key_arns[..], shared CMK)`
# fallback is gone (Phase 1 debt #2).
module "tenant" {
  source   = "./modules/tenant"
  for_each = { for t in var.tenants : t.tenant_id => t }

  naming_prefix   = local.naming_prefix
  tenant_id       = each.value.tenant_id
  organization_id = each.value.organization_id
  display_name    = each.value.display_name
  contract_ref    = each.value.contract_ref
  residency       = each.value.residency
  data_plane      = each.value.data_plane

  # The tenant database lives on the shared RDS instance (topology §7.2/§9.1). The
  # module refuses (precondition) when it does not exist.
  database_host = try(module.database_rds[0].endpoint, "")
  database_port = try(module.database_rds[0].port, 5432)

  cors_allowed_origins = ["https://${local.fqdn}"]

  # The compute host assumes each tenant role for per-job STS creds (AXI-1299).
  # Empty until the EC2 stack exists (dev/staging scaffold-only) → module falls
  # back to the account root, governed by the caller's IAM policy.
  assume_role_principal_arns = compact([try(module.compute_ec2[0].instance_role_arn, "")])

  tags = local.base_tags
}

# Plan-time guard for the tenant set: only exists when at least one tenant is
# declared (count 0 today → nothing planned). A tenant cannot be provisioned
# without the shared RDS instance and the control-plane registry endpoint +
# provisioner credential (Design A's row write would otherwise fail AFTER the data
# plane exists). Preconditions on known values fail the PLAN, so nothing is applied
# when one does not hold — no depends_on needed (and none wanted: it would defer
# the module's data sources to apply time).
resource "terraform_data" "tenant_provisioning_preconditions" {
  count = length(var.tenants) > 0 ? 1 : 0

  input = sort(keys({ for t in var.tenants : t.tenant_id => t }))

  lifecycle {
    precondition {
      condition     = var.use_hds_data_stack
      error_message = "var.tenants is non-empty but use_hds_data_stack = false: tenant databases live on the shared RDS instance, which only exists on the HDS data stack (FR7, §7.2)."
    }
    precondition {
      condition     = var.control_plane_registry_url != ""
      error_message = "var.tenants is non-empty but control_plane_registry_url is empty: the Tenant Registry row is written in the same apply (Design A, FR19)."
    }
    precondition {
      condition     = nonsensitive(var.control_plane_provisioner_token != "")
      error_message = "var.tenants is non-empty but control_plane_provisioner_token is empty (supply it as TF_VAR_control_plane_provisioner_token at apply time)."
    }
  }
}

# Admin connection to the SHARED RDS instance, used ONLY by modules/tenant to
# create each tenant's database/roles/grants. Uses the RDS master credential
# (admin-only, already in state via modules/database-rds); never reaches a runtime.
# RDS is in private subnets: the apply must run where it can reach the instance —
# by default its private endpoint, or a tunnel (SSM port-forward) via
# var.tenant_db_admin_host/port. The provider connects lazily: with zero tenants
# it is never contacted (the GitHub-hosted plan/apply stays unaffected).
provider "postgresql" {
  host            = var.tenant_db_admin_host != "" ? var.tenant_db_admin_host : try(module.database_rds[0].endpoint, "")
  port            = var.tenant_db_admin_port != 0 ? var.tenant_db_admin_port : try(module.database_rds[0].port, 5432)
  database        = try(module.database_rds[0].db_name, "postgres")
  username        = try(module.database_rds[0].username, "")
  password        = try(module.database_rds[0].password, "")
  sslmode         = "require"
  superuser       = false # RDS master is rds_superuser, not a real superuser
  connect_timeout = 15
}

# The control plane's provisioner endpoint (Tenant Registry upsert, Design A).
# Placeholder URI when unset: with zero tenants the provider is never contacted; a
# non-empty tenant set is refused at plan time above unless the URL is supplied.
provider "restapi" {
  uri                  = var.control_plane_registry_url != "" ? var.control_plane_registry_url : "https://control-plane.invalid"
  write_returns_object = true
  id_attribute         = "tenantId"
  timeout              = 30

  headers = {
    Authorization = "Bearer ${var.control_plane_provisioner_token}"
    Content-Type  = "application/json"
  }
}

# ---------------- Dedicated single-tenant isolation cell (Design B · FR19/AC3) ----------------
# AXI-1308 — the optional, as-needed TARGET on top of modules/tenant (unchanged):
# one tenant gets its OWN RDS instance instead of a database on the shared one.
# null (default) plans nothing; a tenant is added here only by a reviewed code
# change (the provider alias below cannot be parameterized over a dynamic list —
# see var.dedicated_cell_tenant and docs/tenant-provisioning.md § Design B).

module "tenant_dedicated_cell_rds" {
  source = "./modules/tenant-dedicated-instance"
  count  = var.dedicated_cell_tenant != null ? 1 : 0

  naming_prefix          = local.naming_prefix
  environment            = var.environment
  tenant_id              = var.dedicated_cell_tenant.tenant_id
  kms_key_arn            = module.kms.key_arn
  subnet_ids             = module.network[0].private_subnet_ids
  vpc_security_group_ids = [module.network[0].data_security_group_id]
  instance_class         = var.dedicated_cell_tenant.instance_class
  allocated_storage      = var.dedicated_cell_tenant.allocated_storage
  max_allocated_storage  = var.dedicated_cell_tenant.max_allocated_storage
  multi_az               = var.dedicated_cell_tenant.multi_az
  backup_retention_days  = var.dedicated_cell_tenant.backup_retention_days
  tags                   = local.base_tags
}

# Plan-time guard mirroring terraform_data.tenant_provisioning_preconditions above,
# for the dedicated-cell target.
resource "terraform_data" "dedicated_cell_preconditions" {
  count = var.dedicated_cell_tenant != null ? 1 : 0

  input = var.dedicated_cell_tenant.tenant_id

  lifecycle {
    precondition {
      condition     = var.use_hds_data_stack
      error_message = "var.dedicated_cell_tenant is set but use_hds_data_stack = false: a dedicated cell needs the private data-tier subnets (FR19/§7.2)."
    }
    precondition {
      condition     = var.control_plane_registry_url != ""
      error_message = "var.dedicated_cell_tenant is set but control_plane_registry_url is empty: the Tenant Registry row is written in the same apply (Design A row-write mechanism, reused by Design B)."
    }
    precondition {
      condition     = nonsensitive(var.control_plane_provisioner_token != "")
      error_message = "var.dedicated_cell_tenant is set but control_plane_provisioner_token is empty (supply it as TF_VAR_control_plane_provisioner_token at apply time)."
    }
    # Cross-variable check (needs var.tenants, not just var.dedicated_cell_tenant
    # itself) — kept as a precondition here rather than a `validation` block on
    # the variable, because a variable `validation` referencing another
    # variable requires Terraform >= 1.9 and this environment is pinned to
    # Terraform 1.7 (terraform-ci.yml / terraform-cd.yml / scripts/deploy.sh).
    precondition {
      condition     = !contains([for t in var.tenants : t.tenant_id], var.dedicated_cell_tenant.tenant_id)
      error_message = "dedicated_cell_tenant.tenant_id must not also appear in var.tenants: a tenant is provisioned by exactly one target (shared Design A, or this dedicated Design B cell), never both."
    }
  }
}

# Admin connection to the DEDICATED instance — an explicit alias, never the default
# `postgresql` provider above (which stays pointed at the shared instance). Lazy:
# with var.dedicated_cell_tenant = null this alias is declared but never contacted
# (same non-disruption shape as the default provider, NFR6/AC15).
provider "postgresql" {
  alias = "dedicated_cell"

  host            = var.dedicated_cell_db_admin_host != "" ? var.dedicated_cell_db_admin_host : try(module.tenant_dedicated_cell_rds[0].endpoint, "")
  port            = var.dedicated_cell_db_admin_port != 0 ? var.dedicated_cell_db_admin_port : try(module.tenant_dedicated_cell_rds[0].port, 5432)
  database        = try(module.tenant_dedicated_cell_rds[0].db_name, "postgres")
  username        = try(module.tenant_dedicated_cell_rds[0].username, "")
  password        = try(module.tenant_dedicated_cell_rds[0].password, "")
  sslmode         = "require"
  superuser       = false
  connect_timeout = 15
}

# modules/tenant REUSED, unchanged (not duplicated) — re-pointed at the dedicated
# instance via the aliased provider instead of the shared one. data_plane is forced
# to "dedicated": a Design-B cell has no shared-instance fallback to protect, so
# there is nothing for the "shared" value to mean here.
module "tenant_dedicated_cell" {
  source = "./modules/tenant"
  count  = var.dedicated_cell_tenant != null ? 1 : 0

  providers = {
    postgresql = postgresql.dedicated_cell
  }

  naming_prefix   = local.naming_prefix
  tenant_id       = var.dedicated_cell_tenant.tenant_id
  organization_id = var.dedicated_cell_tenant.organization_id
  display_name    = var.dedicated_cell_tenant.display_name
  contract_ref    = var.dedicated_cell_tenant.contract_ref
  residency       = var.dedicated_cell_tenant.residency
  data_plane      = "dedicated"

  database_host = try(module.tenant_dedicated_cell_rds[0].endpoint, "")
  database_port = try(module.tenant_dedicated_cell_rds[0].port, 5432)

  cors_allowed_origins       = ["https://${local.fqdn}"]
  assume_role_principal_arns = compact([try(module.compute_ec2[0].instance_role_arn, "")])

  tags = local.base_tags
}

# ---------------- Registry (ECR) ----------------
# ECR repositories are account-shared and owned by the dedicated `../shared` state
# (FR8/AC8) — never by a per-environment (dev/staging/production) state, so a stray
# dev apply/destroy can no longer touch production's images. Every environment reads
# the registry URL / pull role from that state; none of them create it.

data "terraform_remote_state" "shared" {
  backend = "s3"

  config = {
    bucket = var.shared_state_bucket
    key    = var.shared_state_key
    region = var.shared_state_region
  }
}

# ---------------- Secrets (SSM Parameter Store) ----------------

module "secrets" {
  source = "./modules/secrets"

  naming_prefix = local.naming_prefix
  environment   = var.environment

  # Lightsail SSM-read role only for the legacy compute path; EC2/HDS uses its own profile.
  create_lightsail_iam = var.use_legacy_stack

  # Legacy stack -> Neon; new HDS stack -> RDS + ElastiCache (FR2/FR5). Mongo (event
  # store) is the in-region self-hosted container for every stack — Atlas has been
  # decommissioned (FR3).
  postgres_url = var.use_legacy_stack ? try(module.database_neon[0].connection_string, "") : try(module.database_rds[0].connection_string, "")
  # Least-privilege pilot-tenant role (FR10/NFR2/AC8) — only exists on the RDS/HDS
  # path (see db/01_pilot_tenant_app_role.sql). Empty on the legacy Neon path, which
  # falls back to postgres_url (master) inside modules/secrets.
  postgres_app_url    = var.use_legacy_stack ? "" : try(module.database_rds[0].app_runtime_connection_string, "")
  redis_url           = var.use_hds_data_stack ? try(module.cache_redis[0].redis_url, "") : ""
  publish_redis_url   = var.use_hds_data_stack
  s3_artifacts_bucket = module.storage.artifacts_bucket_name
  s3_uploads_bucket   = module.storage.uploads_bucket_name
  s3_system_bucket    = module.storage.system_bucket_name
  s3_region           = var.aws_region
  ecr_registry        = data.terraform_remote_state.shared.outputs.registry_url
  domain              = local.fqdn
  fqdn                = local.fqdn
  mailjet_api_key     = var.mailjet_api_key
  mailjet_secret_key  = var.mailjet_secret_key

  guided_analysis_anthropic_api_key = var.guided_analysis_anthropic_api_key
  tags                              = local.base_tags
}

# ---------------- Database — Neon (Postgres) ----------------

module "database_neon" {
  source = "./modules/database-neon"
  count  = var.use_legacy_stack ? 1 : 0

  naming_prefix             = local.naming_prefix
  environment               = var.environment
  region_id                 = var.neon_project_region_id
  compute_min_cu            = var.neon_compute_min_cu
  compute_max_cu            = var.neon_compute_max_cu
  autosuspend_seconds       = var.neon_autosuspend_seconds
  history_retention_seconds = var.neon_history_retention_seconds
}

# ---------------- HDS data stack (parallel stand-up) — FR1 / FR2 / NFR7 ----------------
# Gated by var.use_hds_data_stack. Stands up the new private network + RDS Postgres
# alongside the live stack so it can be migrated and tested before cutover (S13).

module "network" {
  source = "./modules/network"
  count  = var.use_hds_data_stack ? 1 : 0

  naming_prefix = local.naming_prefix
  environment   = var.environment
  vpc_cidr      = var.vpc_cidr
  tags          = local.base_tags
}

module "database_rds" {
  source = "./modules/database-rds"
  count  = var.use_hds_data_stack ? 1 : 0

  naming_prefix          = local.naming_prefix
  environment            = var.environment
  kms_key_arn            = module.kms.key_arn
  subnet_ids             = module.network[0].private_subnet_ids
  vpc_security_group_ids = [module.network[0].data_security_group_id]
  instance_class         = var.rds_instance_class
  allocated_storage      = var.rds_allocated_storage
  multi_az               = var.rds_multi_az
  backup_retention_days  = var.rds_backup_retention_days
  tags                   = local.base_tags
}

# Provider-native EC2 compute (replaces Lightsail when use_ec2_compute = true).
module "compute_ec2" {
  source = "./modules/compute-ec2"
  count  = (var.use_ec2_compute && var.use_hds_data_stack) ? 1 : 0

  # Wait for the SSM params (and their upstream RDS/ElastiCache) to exist before the
  # instance boots — cloud-init reads them at first boot. module.secrets.parameter_prefix
  # is a plain string, so without this the EC2 can boot before the params are written.
  depends_on = [module.secrets]

  naming_prefix         = local.naming_prefix
  environment           = var.environment
  aws_region            = var.aws_region
  instance_type         = var.ec2_instance_type
  vpc_id                = module.network[0].vpc_id
  subnet_id             = module.network[0].public_subnet_ids[0]
  app_security_group_id = module.network[0].app_security_group_id
  key_name              = var.lightsail_key_pair_name
  ssm_parameter_prefix  = module.secrets.parameter_prefix
  ecr_registry          = data.terraform_remote_state.shared.outputs.registry_url
  fqdn                  = local.fqdn
  data_cmk_arn          = module.kms.key_arn
  # Named shared platform buckets only — removes the former `${naming_prefix}-*`
  # wildcard S3 grant so the host can never reach a per-tenant bucket (FR11/AC6).
  platform_bucket_arns = module.storage.all_bucket_arns
  backend_image_tag    = var.backend_image_tag
  biocompute_image_tag = var.biocompute_image_tag
  frontend_image_tag   = var.frontend_image_tag
  use_ssm_image_tags   = var.use_ssm_image_tags
  tags                 = local.base_tags
}

# Managed Redis (ElastiCache) — FR5. Private subnets + data SG; CMK-encrypted.
module "cache_redis" {
  source = "./modules/cache-redis"
  count  = var.use_hds_data_stack ? 1 : 0

  naming_prefix           = local.naming_prefix
  environment             = var.environment
  subnet_ids              = module.network[0].private_subnet_ids
  vpc_security_group_ids  = [module.network[0].data_security_group_id]
  kms_key_arn             = module.kms.key_arn
  num_cache_clusters      = var.redis_num_cache_clusters
  snapshot_retention_days = var.redis_snapshot_retention_days
  tags                    = local.base_tags
}

# ---------------- Compute (Lightsail) ----------------

module "compute" {
  source = "./modules/compute"
  count  = var.use_legacy_stack ? 1 : 0

  naming_prefix     = local.naming_prefix
  environment       = var.environment
  aws_region        = var.aws_region
  availability_zone = var.lightsail_availability_zone
  blueprint_id      = var.lightsail_blueprint_id
  bundle_id         = var.lightsail_bundle_id
  key_pair_name     = var.lightsail_key_pair_name
  fqdn              = local.fqdn

  ssm_parameter_prefix = module.secrets.parameter_prefix
  ssm_iam_role_arn     = module.secrets.lightsail_iam_role_arn
  ecr_registry         = data.terraform_remote_state.shared.outputs.registry_url
  ecr_pull_role_arn    = data.terraform_remote_state.shared.outputs.pull_role_arn

  backend_image_tag    = var.backend_image_tag
  biocompute_image_tag = var.biocompute_image_tag
  frontend_image_tag   = var.frontend_image_tag
  use_ssm_image_tags   = var.use_ssm_image_tags

  # When CloudFront fronts the VM, Caddy on the VM serves plain HTTP on :80
  # and stops managing certs. Keep these toggles in lockstep — flipping one
  # without the other breaks the request path.
  behind_proxy = var.use_cloudfront_edge

  tags = local.base_tags

  depends_on = [
    module.secrets,
    module.database_neon,
  ]
}

# ---------------- DNS (Route 53 — optional) ----------------
# Only created when var.use_route53 = true. Default deployment manages DNS
# manually at the registrar (Microsoft 365) — see providers/aws/README.md §0.4.

module "dns" {
  source = "./modules/dns"
  count  = var.use_route53 ? 1 : 0

  domain      = var.domain
  fqdn        = local.fqdn
  static_ip   = try(module.compute[0].static_ip, try(module.compute_ec2[0].public_ip, null))
  environment = var.environment
}

# ---------------- Edge (CloudFront + ACM) — optional ----------------
# Only created when var.use_cloudfront_edge = true. See `variable
# use_cloudfront_edge` in variables.tf for the why and the operator
# checklist for the two manual DNS records.

module "edge" {
  source = "./modules/edge"
  count  = var.use_cloudfront_edge ? 1 : 0

  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  fqdn       = local.fqdn
  origin_ip  = try(module.compute[0].static_ip, try(module.compute_ec2[0].public_ip, null))
  aws_region = var.aws_region
  tags       = local.base_tags
}

# ---------------- Alerting (FR12 / AC12) ----------------
# Actionable alarms for whatever resources this env actually has — no-ops (empty
# string) skip the corresponding alarm inside the module, so this is safe to leave
# wired unconditionally across dev/staging/production.

module "alerting" {
  source = "./modules/alerting"

  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  naming_prefix = local.naming_prefix
  environment   = var.environment
  tags          = local.base_tags
  kms_key_arn   = module.kms.key_arn

  alert_email                = var.alert_email
  disk_threshold_percent     = var.alert_disk_threshold_percent
  ec2_instance_id            = try(module.compute_ec2[0].instance_id, "")
  rds_instance_id            = try(module.database_rds[0].instance_id, "")
  redis_replication_group_id = try(module.cache_redis[0].replication_group_id, "")
  acm_certificate_arn        = try(module.edge[0].acm_certificate_arn, "")
}
