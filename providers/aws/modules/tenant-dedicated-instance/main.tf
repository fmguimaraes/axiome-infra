# Dedicated RDS instance for ONE tenant's isolation cell — FR19 (AC3), Design B.
#
# AXI-1301 (modules/tenant) already turns a tenant declaration into a complete
# data plane + Tenant Registry row, but it always targets the SHARED RDS instance
# (var.database_host on providers/aws/main.tf's module.database_rds) — Design A.
# This module is the Design-B TARGET: it stands up a single-tenant RDS instance so
# modules/tenant can be re-pointed at it instead (root main.tf, module
# "tenant_dedicated_cell"). Nothing inside modules/tenant changes — "a registry/
# Terraform target change, not a re-architecture" (epic AXI-1293).
#
# This module creates ONLY the instance (admin credential, subnet group, storage).
# It does not create any tenant database, role or grant — modules/tenant does that,
# against THIS instance's postgresql provider (an explicit provider alias passed in
# at the root, since Terraform providers cannot be parameterized dynamically per
# for_each key). See docs/tenant-provisioning.md § Design B.

resource "random_password" "admin" {
  length  = 32
  special = false
}

locals {
  name = "${var.naming_prefix}-tenant-${var.tenant_id}-pg"
}

resource "aws_db_subnet_group" "this" {
  name       = local.name
  subnet_ids = var.subnet_ids

  tags = merge(var.tags, { Name = local.name, TenantId = var.tenant_id })

  lifecycle {
    precondition {
      condition     = length(var.subnet_ids) > 0
      error_message = "subnet_ids is empty: a dedicated tenant cell needs the private data-tier subnets (use_hds_data_stack = true) before its own RDS instance can be provisioned (FR19)."
    }
  }
}

resource "aws_db_instance" "this" {
  identifier     = local.name
  engine         = "postgres"
  engine_version = var.engine_version
  instance_class = var.instance_class

  allocated_storage     = var.allocated_storage
  max_allocated_storage = var.max_allocated_storage

  # This is the RDS master (admin-only) credential: it is used solely by the root's
  # aliased `postgresql` provider to create the tenant's owner/app roles and
  # database (same split as the shared instance's own master credential — never a
  # runtime credential). It is not the registry's databaseRef.secretRef; that still
  # comes from modules/tenant's own Secrets Manager entry for this tenant.
  db_name  = "postgres"
  username = "tenant_admin"
  password = random_password.admin.result

  db_subnet_group_name   = aws_db_subnet_group.this.name
  vpc_security_group_ids = var.vpc_security_group_ids

  storage_encrypted = true
  kms_key_id        = var.kms_key_arn

  multi_az                  = var.multi_az
  backup_retention_period   = var.backup_retention_days
  deletion_protection       = var.environment == "production"
  skip_final_snapshot       = var.environment != "production"
  final_snapshot_identifier = var.environment == "production" ? "${local.name}-final" : null

  tags = merge(var.tags, { Name = local.name, TenantId = var.tenant_id, Purpose = "tenant-dedicated-cell" })

  # A tenant's own database holds real data from the moment modules/tenant creates
  # it on this instance. Guard the instance itself the same way the shared one and
  # every other data-bearing tenant resource are guarded (D3/NFR6).
  lifecycle {
    prevent_destroy = true
  }
}
