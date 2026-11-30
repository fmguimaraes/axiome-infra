# Tenant Registry (FR2) pointers for this tenant — the SAME values the registry row
# (restapi_object.registry, Design A) carries when data_plane = "dedicated".
# Every output is a REFERENCE (name / ARN / host). No output carries a password or
# key material (FR5): the DB credentials live only in Secrets Manager, referenced
# by ARN.

output "bucket_name" {
  description = "Per-tenant bucket name — the registry `bucket_ref` (FR2)."
  value       = aws_s3_bucket.tenant.id
}

output "bucket_arn" {
  description = "Per-tenant bucket ARN."
  value       = aws_s3_bucket.tenant.arn
}

output "role_arn" {
  description = "Per-tenant IAM role ARN — the registry `credential_ref` (FR2); the role AXI-1299 assumes for per-job, tenant-scoped credentials (FR12)."
  value       = aws_iam_role.tenant.arn
}

output "role_name" {
  description = "Per-tenant IAM role name."
  value       = aws_iam_role.tenant.name
}

output "residency" {
  description = "Effective data-residency region recorded on the registry row (NFR1)."
  value       = local.residency
}

output "kms_key_ref" {
  description = "ARN of this tenant's OWN CMK (created here, FR18) — the registry `kms_key_ref` (FR2/FR5, a reference, never key material)."
  value       = aws_kms_key.tenant.arn
}

output "kms_key_alias" {
  description = "Alias of the per-tenant CMK."
  value       = aws_kms_alias.tenant.name
}

output "database_ref" {
  description = "The registry `database_ref` (FR2): { host, dbName, secretRef } — secretRef is the runtime credential's Secrets Manager ARN, never the password."
  value       = local.database_ref
}

output "db_owner_secret_ref" {
  description = "Secrets Manager ARN of the database-OWNER (migration) credential — for Prisma migrate / the AXI-1303 copy engine. A reference; operator use only."
  value       = aws_secretsmanager_secret.db_owner.arn
}

output "db_app_role" {
  description = "Name of the per-tenant runtime (DML-only) Postgres role."
  value       = postgresql_role.app.name
}

output "db_owner_role" {
  description = "Name of the per-tenant database-owner (migration) Postgres role."
  value       = postgresql_role.owner.name
}

output "data_plane" {
  description = "\"dedicated\" when the registry row publishes the data-plane pointers, \"shared\" when it does not (tenant still routes to the shared data-plane DB)."
  value       = var.data_plane
}

output "registry_row" {
  description = "The Terraform-owned fields of the Tenant Registry row as written to the control plane (status is server-owned and absent)."
  value       = local.registry_row
}
