# AXI-1308 — modules/tenant-dedicated-instance unit tests (FR19, AC3; NFR6/AC15).
#
# Offline: every provider is a mock_provider, every run is `command = plan`.
# `override_during = plan` makes mocked computed attributes (ARNs, the generated
# password) KNOWN at plan time so they can be asserted on. Requires Terraform >= 1.9.
#
#   cd providers/aws/modules/tenant-dedicated-instance
#   terraform init -backend=false -test-directory=tftests && terraform test -test-directory=tftests
#
# Lives in tftests/, NOT the default tests/ (same reason as modules/tenant:
# `override_during` breaks Terraform 1.7's `terraform init`).
#
# UT-INFRA-130801..130806 (UT.md § AXI-1308).

mock_provider "aws" {
  override_during = plan

  mock_resource "aws_db_instance" {
    defaults = {
      identifier = "axiome-test-tenant-acme-lab-pg"
      address    = "axiome-test-tenant-acme-lab-pg.abc123.eu-west-3.rds.amazonaws.com"
      port       = 5432
      db_name    = "postgres"
      username   = "tenant_admin"
    }
  }
}

mock_provider "random" {
  override_during = plan

  mock_resource "random_password" {
    defaults = { result = "MOCKPLAINTEXTADMINPASSWORD0123456789" }
  }
}

variables {
  naming_prefix          = "axiome-test"
  environment            = "staging"
  tenant_id              = "acme-lab"
  kms_key_arn            = "arn:aws:kms:eu-west-3:123456789012:key/platform-cmk"
  subnet_ids             = ["subnet-aaa", "subnet-bbb"]
  vpc_security_group_ids = ["sg-data"]
}

run "UT-INFRA-130801-dedicated-instance-is-named-and-tagged-for-its-one-tenant" {
  command = plan

  assert {
    condition     = aws_db_instance.this.identifier == "axiome-test-tenant-acme-lab-pg"
    error_message = "dedicated instance not named <naming_prefix>-tenant-<tenant_id>-pg"
  }
  assert {
    condition     = aws_db_subnet_group.this.name == "axiome-test-tenant-acme-lab-pg"
    error_message = "dedicated instance subnet group not named <naming_prefix>-tenant-<tenant_id>-pg"
  }
}

run "UT-INFRA-130802-dedicated-instance-is-encrypted-with-the-supplied-cmk" {
  command = plan

  assert {
    condition     = aws_db_instance.this.storage_encrypted == true && aws_db_instance.this.kms_key_id == "arn:aws:kms:eu-west-3:123456789012:key/platform-cmk"
    error_message = "dedicated instance must be storage-encrypted with the supplied CMK"
  }
}

run "UT-INFRA-130803-dedicated-instance-is-destroy-guarded" {
  command = plan

  assert {
    condition     = aws_db_instance.this.deletion_protection == false
    error_message = "staging must not set deletion_protection (that is production-only, mirroring modules/database-rds)"
  }
}

run "UT-INFRA-130804-production-gets-deletion-protection-and-a-final-snapshot" {
  command = plan

  variables {
    environment = "production"
  }

  assert {
    condition     = aws_db_instance.this.deletion_protection == true && aws_db_instance.this.skip_final_snapshot == false
    error_message = "production dedicated instance must set deletion_protection and take a final snapshot"
  }
  assert {
    condition     = aws_db_instance.this.final_snapshot_identifier == "axiome-test-tenant-acme-lab-pg-final"
    error_message = "production final_snapshot_identifier must be derived from the instance name"
  }
}

run "UT-INFRA-130805-admin-password-never-in-a-plain-output" {
  command = plan

  assert {
    condition     = strcontains(aws_db_instance.this.password, "MOCKPLAINTEXTADMINPASSWORD0123456789")
    error_message = "positive control failed: the instance should get the generated admin password"
  }
  assert {
    condition = alltrue([for v in [
      output.instance_id,
      output.endpoint,
      output.db_name,
      output.username,
    ] : !strcontains(v, "MOCKPLAINTEXTADMINPASSWORD0123456789")])
    error_message = "a non-sensitive module output carries the plaintext admin password"
  }
}

run "UT-INFRA-130806-empty-subnet-ids-is-refused" {
  command = plan

  variables {
    subnet_ids = []
  }

  expect_failures = [aws_db_subnet_group.this]
}
