variable "naming_prefix" {
  description = "Environment naming prefix, e.g. axiome-production. The instance and its subnet group are named <naming_prefix>-tenant-<tenant_id>-pg."
  type        = string
}

variable "environment" {
  type = string
}

variable "tenant_id" {
  description = "Stable tenant identifier (Tenant Registry tenant_id, FR2). Used only for naming/tagging this instance — the database/role names on it are owned by modules/tenant, not by this module."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$", var.tenant_id))
    error_message = "tenant_id must be 3-63 lowercase alphanumeric/hyphen characters (RDS identifier safe)."
  }
}

variable "kms_key_arn" {
  description = "CMK for storage encryption at rest. The platform CMK (module.kms) is reused here, not a new one — this instance holds exactly one tenant's data plane, so a dedicated CMK would duplicate modules/tenant's own per-tenant CMK (FR18) with no added isolation."
  type        = string
}

variable "subnet_ids" {
  description = "Private subnet IDs (data tier) from the network module. Required — this module refuses (precondition) when empty, rather than placing a dedicated cell on the default VPC."
  type        = list(string)
}

variable "vpc_security_group_ids" {
  description = "Data-tier security group (ingress from app SG only — NFR7)."
  type        = list(string)
}

variable "engine_version" {
  type    = string
  default = "16"
}

variable "instance_class" {
  description = "Sized independently of the shared instance (modules/database-rds) — a dedicated cell is provisioned for exactly one tenant's load, which is usually smaller."
  type        = string
  default     = "db.t3.micro"
}

variable "allocated_storage" {
  type    = number
  default = 20
}

variable "max_allocated_storage" {
  type    = number
  default = 100
}

variable "multi_az" {
  type    = bool
  default = false
}

variable "backup_retention_days" {
  type    = number
  default = 7
}

variable "tags" {
  type    = map(string)
  default = {}
}
