# AXI-1308 — providers/aws root: dedicated single-tenant cell wiring + non-disruption
# (FR19/AC3, NFR6/AC15).
#
# Offline: every provider (incl. the us_east_1 alias and the dedicated_cell postgresql
# alias) is a mock_provider, the shared-ECR remote state is overridden, and every run
# is `command = plan` against the PRODUCTION tfvars shape (HDS data stack + EC2
# compute) — the same shape tftests/tenants.tftest.hcl uses. Requires Terraform >= 1.9.
#
#   cd providers/aws
#   terraform init -backend=false -test-directory=tftests && terraform test -test-directory=tftests
#
# Lives in tftests/, NOT the default tests/ (same CI/CD Terraform-1.7 reason as
# tftests/tenants.tftest.hcl).
#
# UT-INFRA-130807..130811 (UT.md § AXI-1308).

mock_provider "aws" {
  override_during = plan

  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_data "aws_region" {
    defaults = { name = "eu-west-3" }
  }
  mock_resource "aws_instance" {
    defaults = { id = "i-0123456789abcdef0" }
  }
  mock_resource "aws_db_instance" {
    defaults = {
      identifier = "axiome-test-tenant-reg-cell-pg"
      address    = "axiome-test-tenant-reg-cell-pg.abc123.eu-west-3.rds.amazonaws.com"
      port       = 5432
      db_name    = "postgres"
      username   = "tenant_admin"
    }
  }
  mock_resource "aws_kms_key" {
    defaults = { arn = "arn:aws:kms:eu-west-3:123456789012:key/11111111-tenant-key" }
  }
  mock_resource "aws_s3_bucket" {
    defaults = { id = "axiome-test-tenant-reg-cell", arn = "arn:aws:s3:::axiome-test-tenant-reg-cell" }
  }
  mock_resource "aws_iam_role" {
    defaults = {
      id   = "axiome-test-tenant-reg-cell"
      arn  = "arn:aws:iam::123456789012:role/axiome-test-tenant-reg-cell"
      name = "axiome-test-tenant-reg-cell"
    }
  }
  mock_resource "aws_secretsmanager_secret" {
    defaults = {
      id  = "arn:aws:secretsmanager:eu-west-3:123456789012:secret:axiome-test/tenant/reg-cell/db-app-AbCdEf"
      arn = "arn:aws:secretsmanager:eu-west-3:123456789012:secret:axiome-test/tenant/reg-cell/db-app-AbCdEf"
    }
  }
}

mock_provider "aws" {
  alias           = "us_east_1"
  override_during = plan
}

mock_provider "neon" {}
mock_provider "random" {
  override_during = plan
}
mock_provider "postgresql" {
  override_during = plan
}
mock_provider "postgresql" {
  alias           = "dedicated_cell"
  override_during = plan
}
mock_provider "restapi" {
  override_during = plan
}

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
  environment                     = "production"
  project_name                    = "axiome"
  aws_region                      = "eu-west-3"
  domain                          = "axiomebio.com"
  subdomain                       = "platform"
  use_route53                     = false
  use_hds_data_stack              = true
  use_ec2_compute                 = true
  use_legacy_stack                = false
  control_plane_registry_url      = "https://127.0.0.1:13005"
  control_plane_provisioner_token = "test-token"
}

run "UT-INFRA-130807-no-dedicated-cell-plans-nothing-extra" {
  command = plan

  # Arrange: today's production — var.dedicated_cell_tenant is unset (the default).
  assert {
    condition     = output.dedicated_cell_registry_row == null && output.dedicated_cell_rds_endpoint == null
    error_message = "var.dedicated_cell_tenant = null must plan no dedicated-cell resources (non-disruption, NFR6)"
  }
  assert {
    condition     = length(module.tenant_dedicated_cell_rds) == 0 && length(module.tenant_dedicated_cell) == 0 && length(terraform_data.dedicated_cell_preconditions) == 0
    error_message = "no dedicated-cell module instance or guard must exist while unset"
  }
}

run "UT-INFRA-130808-dedicated-cell-tenant-gets-its-own-instance-and-registry-row" {
  command = plan

  variables {
    dedicated_cell_tenant = {
      tenant_id = "reg-cell"
    }
  }

  assert {
    condition     = length(module.tenant_dedicated_cell_rds) == 1 && length(module.tenant_dedicated_cell) == 1
    error_message = "a dedicated_cell_tenant declaration must plan exactly one dedicated instance and one tenant module instance"
  }
  assert {
    condition     = module.tenant_dedicated_cell[0].data_plane == "dedicated"
    error_message = "a Design-B cell must always publish its data-plane pointers (there is no shared fallback)"
  }
  assert {
    condition     = output.dedicated_cell_registry_row.organizationId == "reg-cell"
    error_message = "dedicated_cell_registry_row output must be populated once var.dedicated_cell_tenant is set"
  }
  assert {
    condition     = length(terraform_data.dedicated_cell_preconditions) == 1
    error_message = "the dedicated-cell guard must exist once var.dedicated_cell_tenant is set"
  }
}

run "UT-INFRA-130809-dedicated-cell-tenant-cannot-also-be-a-shared-tenant" {
  command = plan

  variables {
    tenants = [{
      tenant_id  = "reg-cell"
      data_plane = "shared"
    }]
    dedicated_cell_tenant = {
      tenant_id = "reg-cell"
    }
  }

  # The cross-variable check lives as a precondition on
  # terraform_data.dedicated_cell_preconditions (not a `validation` block on
  # var.dedicated_cell_tenant itself) — a variable `validation` referencing a
  # DIFFERENT variable requires Terraform >= 1.9, and this environment's CI/CD
  # is pinned to Terraform 1.7.
  expect_failures = [terraform_data.dedicated_cell_preconditions]
}

run "UT-INFRA-130810-dedicated-cell-without-registry-endpoint-is-refused-at-plan" {
  command = plan

  variables {
    control_plane_registry_url = ""
    dedicated_cell_tenant = {
      tenant_id = "reg-cell"
    }
  }

  expect_failures = [terraform_data.dedicated_cell_preconditions]
}

run "UT-INFRA-130811-dedicated-cell-database-ref-points-at-the-dedicated-endpoint-not-the-shared-one" {
  command = plan

  variables {
    dedicated_cell_tenant = {
      tenant_id = "reg-cell"
    }
  }

  # The default mock_resource "aws_db_instance" (declared above) gives every
  # aws_db_instance the SAME mocked address, which would make the assertions
  # below pass even if database_ref.host were wired to the SHARED instance by
  # mistake. Override the shared instance's own mocked address to a distinct
  # value so the comparison is a real one.
  override_resource {
    target          = module.database_rds[0].aws_db_instance.this
    override_during = plan
    values = {
      identifier = "axiome-test-shared-pg"
      address    = "axiome-test-shared-pg.shared999.eu-west-3.rds.amazonaws.com"
      port       = 5432
      db_name    = "postgres"
      username   = "tenant_admin"
    }
  }

  assert {
    condition     = module.tenant_dedicated_cell[0].database_ref.host == module.tenant_dedicated_cell_rds[0].endpoint
    error_message = "the dedicated-cell tenant's database_ref.host must be the dedicated instance's own endpoint"
  }
  assert {
    condition     = module.tenant_dedicated_cell[0].database_ref.host != module.database_rds[0].endpoint
    error_message = "the dedicated-cell tenant's database_ref.host must NOT be the shared RDS instance's endpoint (would indicate Design-B wiring fell back to Design A's shared instance)"
  }
  assert {
    condition     = module.tenant_dedicated_cell_rds[0].instance_id != module.database_rds[0].instance_id
    error_message = "the dedicated cell must provision a SEPARATE RDS instance resource from the shared one (two distinct module.*_rds instances in the plan), not reuse it"
  }

  # NOTE on scope: `terraform test` with mocked providers can observe only the
  # VALUES this plan produces (database_ref.host above) — it cannot observe
  # which PROVIDER CONFIGURATION (provider alias) a resource is bound to;
  # that distinct-alias binding (providers = { postgresql =
  # postgresql.dedicated_cell } in main.tf) is verified by code review, not by
  # this test.
}
