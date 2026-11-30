terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.60"
    }
    neon = {
      source  = "kislerdm/neon"
      version = ">= 0.6, < 0.16" # 0.16+ dropped neon_project.default_endpoint_settings
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    # AXI-1301 (modules/tenant): per-tenant database + roles on the shared RDS
    # instance, and the Tenant Registry row via the control-plane API (Design A).
    # Neither is contacted while var.tenants is empty.
    postgresql = {
      source  = "cyrilgdn/postgresql"
      version = "~> 1.25"
    }
    restapi = {
      source  = "Mastercard/restapi"
      version = "~> 2.0"
    }
  }
}
