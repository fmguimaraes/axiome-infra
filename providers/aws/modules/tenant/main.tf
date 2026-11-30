# Per-tenant isolation unit — Terraform `tenant` module (FR18/FR19 · AC9; FR7,
# FR10, FR11, FR5, NFR1, NFR2 · AC1/AC6).
#
# One instance of this module = one tenant's COMPLETE data plane plus its Tenant
# Registry row, created in ONE apply (Design A, §13.6 — the registry row is a
# Terraform resource that depends on the infra it points at):
#
#   1. per-tenant KMS CMK + alias              (FR18, NFR2 — Phase 1 debt #2)
#   2. per-tenant S3 bucket, SSE-KMS with (1)  (FR10)
#   3. per-tenant database on the SHARED RDS instance, owned by a per-tenant
#      owner role, reached at runtime by a per-tenant DML-only app role; PUBLIC
#      CONNECT revoked so no other tenant's role can even open it (FR7–FR9)
#   4. the two DB credentials in Secrets Manager, encrypted with (1) — the
#      registry and every output carry the secret ARN, never the password (FR5)
#   5. per-tenant least-privilege IAM role: this bucket, this key, this tenant's
#      app-credential secret — nothing else, no wildcard resource (FR11/FR12)
#   6. the Tenant Registry row, written LAST via the control plane's idempotent
#      provisioner upsert (restapi_object) — see docs/tenant-provisioning.md
#
# Provisioning order makes an orphan data plane impossible: the row depends on
# every data-plane resource, all of them live in the same state keyed by
# tenant_id, and a partially-failed apply leaves a TRACKED, UNROUTABLE data plane
# (no registry pointer => nothing routes to it) that the next apply converges.
# There is no separate CD seed step that could be skipped (Design B, rejected).
#
# Destroy semantics: every data-bearing resource (KMS key, bucket, database, its
# owner role, the registry row) carries `prevent_destroy`. Removing a tenant from
# var.tenants, or any change that would REPLACE one of them, fails the plan instead
# of dropping data. Offboarding is an explicit, separate procedure — see
# docs/tenant-provisioning.md § Rollback & offboarding.
#
# Instantiated via for_each over var.tenants in providers/aws/main.tf (Factory).
# This module declares no provider blocks; the root configures aws/postgresql/
# restapi and they are inherited.

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  name = "${var.naming_prefix}-tenant-${var.tenant_id}"

  bucket_name = local.name
  role_name   = local.name
  kms_alias   = "alias/${local.name}"

  # Postgres identifiers: lowercase, underscores (hyphens would need quoting
  # everywhere a migration tool interpolates them). tenant_id is already
  # lowercase alnum/hyphen (validated), so this is a total, collision-free map.
  db_ident      = replace(var.tenant_id, "-", "_")
  db_name       = "tenant_${local.db_ident}"
  db_owner_role = "tenant_${local.db_ident}_owner"
  db_app_role   = "tenant_${local.db_ident}_app"

  secret_prefix = "${var.naming_prefix}/tenant/${var.tenant_id}"

  organization_id = var.organization_id != "" ? var.organization_id : var.tenant_id
  display_name    = var.display_name != "" ? var.display_name : var.tenant_id
  residency       = var.residency != "" ? var.residency : data.aws_region.current.name

  # Who may assume the per-tenant role (AXI-1299 per-job STS). Falls back to the
  # account root so the delegation is governed by the caller's IAM policy.
  assume_principals = length(var.assume_role_principal_arns) > 0 ? var.assume_role_principal_arns : [
    "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"
  ]

  database_ref = {
    host      = var.database_host
    dbName    = postgresql_database.tenant.name
    secretRef = aws_secretsmanager_secret.db_app.arn
  }

  # The registry row this module owns (Design A). `data_plane` decides whether the
  # data-plane POINTERS are published: "dedicated" publishes all four together;
  # "shared" publishes none, so a tenant already live on the shared data-plane DB
  # (the MIPP carve-out, FR17) keeps routing there until its cutover flips this
  # declaration (AXI-1304). The four pointers move as ONE unit — a consumer never
  # sees a database pointer without the matching bucket/credential/key.
  # `status` is deliberately absent: it is server-owned (created `provisioning`,
  # advanced by the FR22 gate / cutover) and Terraform never writes it.
  publish_refs = var.data_plane == "dedicated"

  registry_row = {
    tenantId       = var.tenant_id
    organizationId = local.organization_id
    displayName    = local.display_name
    residency      = local.residency
    contractRef    = var.contract_ref != "" ? var.contract_ref : null
    databaseRef    = local.publish_refs ? local.database_ref : null
    bucketRef      = local.publish_refs ? aws_s3_bucket.tenant.id : null
    credentialRef  = local.publish_refs ? aws_iam_role.tenant.arn : null
    kmsKeyRef      = local.publish_refs ? aws_kms_key.tenant.arn : null
  }
}

# ---------------- 1. Per-tenant CMK (FR18 · NFR2 · FR5) ----------------
# A tenant-unique key by construction — there is no shared-CMK fallback for a
# provisioned tenant any more (Phase 1 debt #2 / AXI-1297 TODO closed). The key
# policy is the AWS default (account root may administer; use is governed by IAM),
# so ONLY principals granted it by IAM — this tenant's role below — can use it.
# Destroying it would crypto-shred the tenant's bucket and secrets: guarded.

resource "aws_kms_key" "tenant" {
  description             = "Per-tenant data key for tenant ${var.tenant_id} (${var.naming_prefix})"
  enable_key_rotation     = true
  deletion_window_in_days = var.kms_deletion_window_days

  tags = merge(var.tags, {
    Name     = local.name
    Purpose  = "tenant-data"
    TenantId = var.tenant_id
  })

  lifecycle {
    prevent_destroy = true

    # (Bucket/role name length is already enforced by the AWS provider schema.)
    precondition {
      condition     = length(local.db_owner_role) <= 63
      error_message = "tenant_id is too long for a Postgres identifier (tenant_<id>_owner must be <= 63 characters)."
    }
    precondition {
      condition     = var.residency == "" || var.residency == data.aws_region.current.name
      error_message = "residency differs from the provider region. A non-default residency needs a regional RDS instance + provider (FR19/§9.4) and is not provisioned by this module — refusing rather than placing the tenant in the wrong region (NFR1)."
    }
    precondition {
      condition     = var.database_host != ""
      error_message = "database_host is empty: the shared RDS instance must exist (use_hds_data_stack = true) before a tenant database can be provisioned (FR7)."
    }
  }
}

resource "aws_kms_alias" "tenant" {
  name          = local.kms_alias
  target_key_id = aws_kms_key.tenant.key_id
}

# ---------------- 2. Per-tenant bucket (FR10) ----------------

resource "aws_s3_bucket" "tenant" {
  bucket = local.bucket_name
  tags = merge(var.tags, {
    Purpose  = "tenant-data"
    TenantId = var.tenant_id
  })

  # force_destroy stays false (default): S3 itself refuses to delete a non-empty
  # bucket. prevent_destroy makes the plan fail before it even tries.
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_versioning" "tenant" {
  bucket = aws_s3_bucket.tenant.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_public_access_block" "tenant" {
  bucket                  = aws_s3_bucket.tenant.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# SSE-KMS with THIS tenant's CMK (NFR2/AC1). All object classes — raw uploads,
# canonical Parquet, derived tables, rendered-charts/ — live under this one bucket,
# so every object class is encrypted with the tenant key and sits inside the
# tenant boundary (FR10 — closes DEF-3).
resource "aws_s3_bucket_server_side_encryption_configuration" "tenant" {
  bucket = aws_s3_bucket.tenant.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.tenant.arn
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_cors_configuration" "tenant" {
  count  = length(var.cors_allowed_origins) > 0 ? 1 : 0
  bucket = aws_s3_bucket.tenant.id

  cors_rule {
    allowed_methods = ["PUT", "GET", "HEAD"]
    allowed_origins = var.cors_allowed_origins
    allowed_headers = ["*"]
    expose_headers  = ["ETag"]
    max_age_seconds = 3000
  }
}

# ---------------- 3. Per-tenant database on the SHARED RDS instance (FR7–FR9) ----------------
# Mechanism: the cyrilgdn/postgresql provider, configured in the root against the
# shared instance with the RDS master (admin-only) credential. RDS has no API to
# create a database inside an instance, so a SQL-speaking provider is the only
# declarative, drift-detecting option (roles, database, grants are all read back
# on refresh).
#
# Two roles per tenant, both confined to this one database:
#   * <db>_owner — owns the database and every object in it; the MIGRATION
#     credential (Prisma migrate / the AXI-1303 copy engine run DDL as it).
#   * <db>_app   — the RUNTIME credential: CONNECT on this database, DML on the
#     owner's tables via default privileges. No DDL, no CREATEDB/CREATEROLE.
# There is no all-database role (FR8): neither role can connect to any other
# tenant's database, because PUBLIC's default CONNECT is revoked on each tenant DB.
#
# Passwords are generated by random_password and held in Terraform state (state is
# SSE-KMS encrypted in S3, the same posture as the existing RDS master password);
# they are written to Secrets Manager under the tenant CMK and NEVER emitted as an
# output. Moving to write-only attributes (ephemeral random_password +
# postgresql_role.password_wo + secret_string_wo) needs Terraform >= 1.11 in CI/CD
# (pinned 1.7 today) — recorded as a follow-up in docs/tenant-provisioning.md.

resource "random_password" "db_owner" {
  length  = 32
  special = false
}

resource "random_password" "db_app" {
  length  = 32
  special = false
}

resource "postgresql_role" "owner" {
  name            = local.db_owner_role
  login           = true
  password        = random_password.db_owner.result
  superuser       = false
  create_database = false
  create_role     = false
  replication     = false
  inherit         = false

  # Never let a role removal REASSIGN/DROP OWNED objects as a side effect.
  skip_reassign_owned = true

  lifecycle {
    prevent_destroy = true
  }
}

resource "postgresql_role" "app" {
  name            = local.db_app_role
  login           = true
  password        = random_password.db_app.result
  superuser       = false
  create_database = false
  create_role     = false
  replication     = false
  inherit         = false

  skip_reassign_owned = true
}

resource "postgresql_database" "tenant" {
  name              = local.db_name
  owner             = postgresql_role.owner.name
  allow_connections = true

  # Dropping this would drop the tenant's data: guarded (NFR3/NFR6).
  lifecycle {
    prevent_destroy = true
  }
}

# PUBLIC gets CONNECT/TEMP on every new database by default — that would let ANY
# login role on the shared instance (another tenant's app role included) open this
# database. Revoke it: only the owner and the explicitly granted app role connect.
resource "postgresql_grant" "revoke_public" {
  database    = postgresql_database.tenant.name
  role        = "public"
  object_type = "database"
  privileges  = []
}

resource "postgresql_grant" "app_connect" {
  database    = postgresql_database.tenant.name
  role        = postgresql_role.app.name
  object_type = "database"
  privileges  = ["CONNECT"]
}

# Runtime DML on everything the owner (migrations) creates, in every schema of this
# database — Prisma's per-service schemas included — without a per-schema grant
# step after each migration. No CREATE/TRUNCATE/REFERENCES/TRIGGER.
resource "postgresql_default_privileges" "app_schemas" {
  database    = postgresql_database.tenant.name
  owner       = postgresql_role.owner.name
  role        = postgresql_role.app.name
  object_type = "schema"
  privileges  = ["USAGE"]
}

resource "postgresql_default_privileges" "app_tables" {
  database    = postgresql_database.tenant.name
  owner       = postgresql_role.owner.name
  role        = postgresql_role.app.name
  object_type = "table"
  privileges  = ["SELECT", "INSERT", "UPDATE", "DELETE"]
}

resource "postgresql_default_privileges" "app_sequences" {
  database    = postgresql_database.tenant.name
  owner       = postgresql_role.owner.name
  role        = postgresql_role.app.name
  object_type = "sequence"
  privileges  = ["USAGE", "SELECT"]
}

# ---------------- 4. DB credentials in Secrets Manager (FR5) ----------------
# Standard RDS-secret JSON shape so any consumer can build a connection from it.
# The registry `database_ref.secretRef` is the APP secret's ARN — a reference.

resource "aws_secretsmanager_secret" "db_app" {
  name                    = "${local.secret_prefix}/db-app"
  description             = "Runtime (DML-only) credential for tenant ${var.tenant_id}'s database (FR7/FR8)."
  kms_key_id              = aws_kms_key.tenant.arn
  recovery_window_in_days = 30
  tags                    = merge(var.tags, { TenantId = var.tenant_id })
}

resource "aws_secretsmanager_secret_version" "db_app" {
  secret_id = aws_secretsmanager_secret.db_app.id
  secret_string = jsonencode({
    engine   = "postgres"
    host     = var.database_host
    port     = var.database_port
    dbname   = postgresql_database.tenant.name
    username = postgresql_role.app.name
    password = random_password.db_app.result
  })
}

resource "aws_secretsmanager_secret" "db_owner" {
  name                    = "${local.secret_prefix}/db-owner"
  description             = "Migration (database-owner) credential for tenant ${var.tenant_id}'s database. Operator/migration use only — never a runtime credential."
  kms_key_id              = aws_kms_key.tenant.arn
  recovery_window_in_days = 30
  tags                    = merge(var.tags, { TenantId = var.tenant_id })
}

resource "aws_secretsmanager_secret_version" "db_owner" {
  secret_id = aws_secretsmanager_secret.db_owner.id
  secret_string = jsonencode({
    engine   = "postgres"
    host     = var.database_host
    port     = var.database_port
    dbname   = postgresql_database.tenant.name
    username = postgresql_role.owner.name
    password = random_password.db_owner.result
  })
}

# ---------------- 5. Per-tenant IAM role (FR11 · FR12) ----------------
# Scoped to ONLY this tenant's bucket, KMS key and runtime DB-credential secret.
# No `*` resource, no `${naming_prefix}-*` pattern, no access to any other tenant's
# bucket/key/secret or the shared platform buckets. This is the role AXI-1299
# assumes per job (FR12) and the data plane assumes to read the tenant's DB
# credential (AXI-1302/AXI-2728).

resource "aws_iam_role" "tenant" {
  name = local.role_name

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { AWS = local.assume_principals }
      Action    = "sts:AssumeRole"
    }]
  })

  tags = merge(var.tags, { TenantId = var.tenant_id })
}

resource "aws_iam_role_policy" "tenant_s3" {
  name = "tenant-bucket-access"
  role = aws_iam_role.tenant.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "TenantBucketList"
        Effect   = "Allow"
        Action   = ["s3:ListBucket", "s3:GetBucketLocation"]
        Resource = [aws_s3_bucket.tenant.arn]
      },
      {
        # Object ARNs inside THIS bucket only.
        Sid      = "TenantObjectAccess"
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
        Resource = ["${aws_s3_bucket.tenant.arn}/*"]
      },
      {
        # Writing an SSE-KMS object needs GenerateDataKey, reading needs Decrypt;
        # Decrypt also opens the tenant's Secrets Manager secret.
        Sid      = "TenantKms"
        Effect   = "Allow"
        Action   = ["kms:GenerateDataKey", "kms:Decrypt", "kms:Encrypt", "kms:ReEncryptFrom", "kms:ReEncryptTo", "kms:DescribeKey"]
        Resource = [aws_kms_key.tenant.arn]
      },
      {
        # The RUNTIME DB credential only — the owner (migration) secret is not
        # reachable from a job or the data plane.
        Sid      = "TenantDbCredential"
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
        Resource = [aws_secretsmanager_secret.db_app.arn]
      },
    ]
  })
}

# ---------------- 6. Tenant Registry row (FR19 Design A · FR2) ----------------
# Mechanism: Mastercard/restapi `restapi_object` against the control plane's
# provisioner endpoint (contract in docs/tenant-provisioning.md § Control-plane
# contract). Chosen over writing control_plane_svc.tenant_registry with SQL:
#   * the row keeps going through the control plane's invariants (owner-of-record
#     FK check FR24, KeyReference mirroring of kms_key_ref FR5, audit) instead of a
#     second writer that bypasses them;
#   * it is a REAL resource: create = idempotent PUT (adopts a pre-existing row,
#     never 409s), read = GET on refresh, so an out-of-band edit of any field
#     Terraform owns shows up as drift in the next plan and is reverted on apply;
#   * destroy is not a DELETE: it is prevented here, and even if the guard were
#     lifted the destroy call is the control plane's OFFBOARD transition (status
#     -> offboarding), which never removes the row or touches data.
# Server-owned fields (status, timestamps) are excluded from drift.

resource "restapi_object" "registry" {
  path         = "/internal/tenant-registry"
  object_id    = var.tenant_id
  id_attribute = "tenantId"

  create_method = "PUT"
  create_path   = "/internal/tenant-registry/{id}"
  update_method = "PUT"
  # update/read default to <path>/{id}
  destroy_method = "POST"
  destroy_path   = "/internal/tenant-registry/{id}/offboard"

  data = jsonencode(local.registry_row)

  ignore_changes_to = ["status", "createdAt", "updatedAt"]

  # Written strictly AFTER the whole data plane exists and is locked down: the
  # bucket is encrypted + private, the DB exists with PUBLIC revoked and the app
  # grants in place, the credential secret holds its value, the role policy is
  # attached. (Most of these are already implicit via local.registry_row; the
  # explicit list covers the ones that are not referenced.)
  depends_on = [
    aws_kms_alias.tenant,
    aws_s3_bucket_versioning.tenant,
    aws_s3_bucket_public_access_block.tenant,
    aws_s3_bucket_server_side_encryption_configuration.tenant,
    aws_iam_role_policy.tenant_s3,
    aws_secretsmanager_secret_version.db_app,
    aws_secretsmanager_secret_version.db_owner,
    postgresql_grant.revoke_public,
    postgresql_grant.app_connect,
    postgresql_default_privileges.app_schemas,
    postgresql_default_privileges.app_tables,
    postgresql_default_privileges.app_sequences,
  ]

  lifecycle {
    prevent_destroy = true
  }
}
