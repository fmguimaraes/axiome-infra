# AXI-1301 — providers/aws root: tenant wiring + non-disruption (NFR6/AC15, FR18).
#
# Offline: every provider (incl. the us_east_1 alias) is a mock_provider, the
# shared-ECR remote state is overridden, and every run is `command = plan` against
# the PRODUCTION tfvars shape (HDS data stack + EC2 compute). Requires Terraform
# >= 1.9 (`override_during`).
#
#   cd providers/aws
#   terraform init -backend=false -test-directory=tftests && terraform test -test-directory=tftests
#
# Lives in tftests/, NOT the default tests/: terraform-cd runs `terraform init` here
# with Terraform 1.7, which would parse tests/*.tftest.hcl and reject
# `override_during` — breaking every production plan/apply.
#
# UT-INFRA-130120..130124 (UT.md § AXI-1301). The "no shared RDS" refusal is a
# module precondition covered by UT-INFRA-130110 — a child-module precondition is
# not an `expect_failures` target from the root.

mock_provider "aws" {
  override_during = plan

  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_data "aws_region" {
    defaults = { name = "eu-west-3" }
  }
  # Fresh-state plan of the root needs a known instance id (alerting `count`).
  mock_resource "aws_instance" {
    defaults = { id = "i-0123456789abcdef0" }
  }
}

mock_provider "aws" {
  alias           = "us_east_1"
  override_during = plan
}

mock_provider "neon" {}
mock_provider "random" {}
mock_provider "postgresql" {}
mock_provider "restapi" {}

override_data {
  target = data.terraform_remote_state.shared
  values = {
    outputs = {
      registry_url  = "123456789012.dkr.ecr.eu-west-3.amazonaws.com"
      pull_role_arn = "arn:aws:iam::123456789012:role/ecr-pull"
    }
  }
}

# Production shape (environments/production/terraform.tfvars).
variables {
  environment        = "production"
  project_name       = "axiome"
  aws_region         = "eu-west-3"
  domain             = "axiomebio.com"
  subdomain          = "platform"
  use_route53        = false
  use_hds_data_stack = true
  use_ec2_compute    = true
  use_legacy_stack   = false
}

run "UT-INFRA-130120-empty-tenant-set-plans-zero-tenant-resources" {
  command = plan

  # Arrange: today's production — no tenant declared (the default).
  assert {
    condition = (
      length(output.tenant_bucket_refs) == 0 &&
      length(output.tenant_credential_refs) == 0 &&
      length(output.tenant_kms_key_refs) == 0 &&
      length(output.tenant_database_refs) == 0 &&
      length(output.tenant_db_owner_secret_refs) == 0 &&
      length(output.tenant_registry_rows) == 0
    )
    error_message = "var.tenants = [] must plan no tenant module instance (non-disruption, NFR6)"
  }
  assert {
    condition     = length(terraform_data.tenant_provisioning_preconditions) == 0
    error_message = "the tenant-provisioning guard must not exist while no tenant is declared"
  }
}

run "UT-INFRA-130121-declared-tenant-gets-one-module-instance-keyed-by-tenant-id" {
  command = plan

  variables {
    tenants = [{
      tenant_id  = "f371ce3f-86ca-40de-9242-5b2aeed7d068"
      data_plane = "shared"
    }]
    control_plane_registry_url      = "https://127.0.0.1:13005"
    control_plane_provisioner_token = "test-token"
  }

  assert {
    condition     = keys(output.tenant_kms_key_refs) == ["f371ce3f-86ca-40de-9242-5b2aeed7d068"]
    error_message = "a declared tenant must get exactly one module instance keyed by tenant_id"
  }
  assert {
    condition     = output.tenant_registry_rows["f371ce3f-86ca-40de-9242-5b2aeed7d068"].databaseRef == null
    error_message = "a data_plane = shared tenant must not publish its database pointer"
  }
  assert {
    condition     = output.tenant_registry_rows["f371ce3f-86ca-40de-9242-5b2aeed7d068"].organizationId == "f371ce3f-86ca-40de-9242-5b2aeed7d068"
    error_message = "organization_id must default to tenant_id"
  }
  assert {
    condition     = length(terraform_data.tenant_provisioning_preconditions) == 1
    error_message = "the tenant-provisioning guard must exist once a tenant is declared"
  }
}

run "UT-INFRA-130122-tenant-without-registry-endpoint-is-refused-at-plan" {
  command = plan

  variables {
    tenants = [{
      tenant_id  = "acme-lab"
      data_plane = "dedicated"
    }]
    control_plane_registry_url      = ""
    control_plane_provisioner_token = "test-token"
  }

  expect_failures = [terraform_data.tenant_provisioning_preconditions]
}

run "UT-INFRA-130123-legacy-per-tenant-kms-arn-map-is-refused" {
  command = plan

  variables {
    tenant_kms_key_arns = {
      acme-lab = "arn:aws:kms:eu-west-3:123456789012:key/shared"
    }
  }

  expect_failures = [var.tenant_kms_key_arns]
}

run "UT-INFRA-130124-tenant-without-explicit-data-plane-is-refused" {
  command = plan

  variables {
    tenants = [{
      tenant_id  = "acme-lab"
      data_plane = "auto"
    }]
  }

  expect_failures = [var.tenants]
}
