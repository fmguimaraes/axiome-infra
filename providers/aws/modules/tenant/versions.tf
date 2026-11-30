terraform {
  # Module code is 1.7-compatible (CI/CD pin). Its `terraform test` suite
  # (tftests/*.tftest.hcl) uses mock_provider `override_during`, which needs >= 1.9.
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.60"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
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
