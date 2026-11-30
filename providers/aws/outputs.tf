output "fqdn" {
  description = "Public FQDN of this environment (computed from subdomain + domain). DNS A record is created by Terraform only when use_route53 = true; otherwise configure it manually at the registrar."
  value       = local.fqdn
}

output "dns_managed_by_terraform" {
  description = "Whether the A record for fqdn is managed by Terraform (Route 53). When false, point fqdn at lightsail_static_ip manually at the registrar."
  value       = var.use_route53
}

output "lightsail_static_ip" {
  description = "Lightsail static IP for SSH and DNS. null once use_legacy_stack = false."
  value       = try(module.compute[0].static_ip, null)
}

output "lightsail_instance_name" {
  description = "Lightsail instance name. null once use_legacy_stack = false."
  value       = try(module.compute[0].instance_name, null)
}

output "ecr_registry_url" {
  description = "ECR registry URL (account-shared)"
  value       = data.terraform_remote_state.shared.outputs.registry_url
}

output "neon_connection_string" {
  description = "Neon Postgres connection string (sensitive). null when use_legacy_stack = false."
  value       = try(module.database_neon[0].connection_string, null)
  sensitive   = true
}

output "s3_artifacts_bucket" {
  description = "S3 artifacts bucket"
  value       = module.storage.artifacts_bucket_name
}

output "s3_uploads_bucket" {
  description = "S3 uploads bucket"
  value       = module.storage.uploads_bucket_name
}

output "s3_system_bucket" {
  description = "S3 system bucket"
  value       = module.storage.system_bucket_name
}

# ---------------- Per-tenant provisioning (FR18/FR19 · AC9) ----------------
# Registry pointers (FR2) for every provisioned tenant, keyed by tenant_id — the
# same values modules/tenant writes onto the Tenant Registry row (Design A) when the
# tenant's data_plane = "dedicated". References only: no output carries a password
# or key material (FR5). Empty while var.tenants is empty.

output "tenant_bucket_refs" {
  description = "Map tenant_id -> per-tenant bucket name (registry `bucket_ref`, FR2)."
  value       = { for id, m in module.tenant : id => m.bucket_name }
}

output "tenant_credential_refs" {
  description = "Map tenant_id -> per-tenant IAM role ARN (registry `credential_ref`, FR2; assumed by AXI-1299 for per-job creds)."
  value       = { for id, m in module.tenant : id => m.role_arn }
}

output "tenant_kms_key_refs" {
  description = "Map tenant_id -> the tenant's OWN CMK ARN, created by modules/tenant (registry `kms_key_ref`, FR2/FR5/FR18 — a reference, never key material)."
  value       = { for id, m in module.tenant : id => m.kms_key_ref }
}

output "tenant_database_refs" {
  description = "Map tenant_id -> registry `database_ref` { host, dbName, secretRef } (FR2/FR7). secretRef is the Secrets Manager ARN of the runtime credential, never the password."
  value       = { for id, m in module.tenant : id => m.database_ref }
}

output "tenant_db_owner_secret_refs" {
  description = "Map tenant_id -> Secrets Manager ARN of the database-owner (migration) credential. Operator/migration use only (AXI-1303 / Prisma migrate)."
  value       = { for id, m in module.tenant : id => m.db_owner_secret_ref }
}

output "tenant_registry_rows" {
  description = "Map tenant_id -> the Terraform-owned Tenant Registry row fields written to the control plane (status is server-owned)."
  value       = { for id, m in module.tenant : id => m.registry_row }
}

# ---------------- Dedicated single-tenant isolation cell (FR19/AC3, Design B) ----------------
# null/empty while var.dedicated_cell_tenant is unset (non-disruption, NFR6).

output "dedicated_cell_registry_row" {
  description = "The Terraform-owned Tenant Registry row fields for the dedicated-cell tenant (status is server-owned). null until var.dedicated_cell_tenant is set."
  value       = try(module.tenant_dedicated_cell[0].registry_row, null)
}

output "dedicated_cell_rds_endpoint" {
  description = "Dedicated RDS instance endpoint for the Design-B cell. null until var.dedicated_cell_tenant is set."
  value       = try(module.tenant_dedicated_cell_rds[0].endpoint, null)
}

output "ssm_parameter_prefix" {
  description = "SSM Parameter Store prefix where runtime config is stored"
  value       = module.secrets.parameter_prefix
}

# ---------------- HDS data stack outputs (use_hds_data_stack / use_ec2_compute) ----------------

output "ec2_public_ip" {
  description = "Elastic IP of the EC2 compute. Point the Microsoft 365 A record (platform.axiomebio.com) at this (FR7). null until use_ec2_compute = true."
  value       = try(module.compute_ec2[0].public_ip, null)
}

output "rds_endpoint" {
  description = "RDS Postgres endpoint host. null until use_hds_data_stack = true."
  value       = try(module.database_rds[0].endpoint, null)
}

output "rds_connection_string_admin" {
  description = "Master (admin) RDS connection string, for one-off operator use only — e.g. running providers/aws/db/01_pilot_tenant_app_role.sql. Never wired into app runtime secrets (FR10/NFR2). null until use_hds_data_stack = true."
  value       = try(module.database_rds[0].connection_string, null)
  sensitive   = true
}

output "rds_app_runtime_password" {
  description = "Password for the least-privilege pilot-tenant role (FR10/NFR2), needed as the -v app_password= argument when running providers/aws/db/01_pilot_tenant_app_role.sql. null until use_hds_data_stack = true."
  value       = try(module.database_rds[0].app_runtime_password, null)
  sensitive   = true
}

output "redis_endpoint" {
  description = "ElastiCache primary endpoint. null until use_hds_data_stack = true."
  value       = try(module.cache_redis[0].primary_endpoint, null)
}

# ---------------- Edge outputs (only populated when use_cloudfront_edge = true) ----------------

output "cloudfront_domain_name" {
  description = "CloudFront distribution domain. After ACM validates, create a CNAME at the registrar: <fqdn> -> this value (replacing the prior A record pointing at lightsail_static_ip)."
  value       = try(module.edge[0].cloudfront_domain_name, null)
}

output "cloudfront_distribution_id" {
  description = "CloudFront distribution ID — useful for cache invalidations."
  value       = try(module.edge[0].cloudfront_distribution_id, null)
}

output "acm_certificate_arn" {
  description = "ARN of the edge ACM certificate (us-east-1)."
  value       = try(module.edge[0].acm_certificate_arn, null)
}

output "acm_validation_records" {
  description = "DNS records to add at the registrar for ACM validation (paste into Microsoft 365)."
  value       = try(module.edge[0].acm_validation_records, [])
}

# ---------------- Alerting outputs (FR12 / AC12) ----------------

output "alerts_sns_topic_arn" {
  description = "SNS topic ARN receiving operational alarms (disk, EC2/RDS/ElastiCache health, RDS backup failure). Subscribe additional protocols after apply if alert_email wasn't set."
  value       = module.alerting.sns_topic_arn
}

output "acm_alerts_sns_topic_arn" {
  description = "us-east-1 SNS topic ARN receiving ACM certificate approaching-expiry notifications. null unless use_cloudfront_edge = true."
  value       = module.alerting.acm_sns_topic_arn
}
