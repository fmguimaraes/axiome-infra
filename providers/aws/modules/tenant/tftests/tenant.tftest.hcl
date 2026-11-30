# AXI-1301 — modules/tenant unit tests (FR18/FR19 · AC9; FR5/FR7/FR11/NFR1/NFR2).
#
# Offline: every provider is a mock_provider, every run is `command = plan`
# (nothing is created — not even in memory past the plan, which also keeps
# prevent_destroy out of the test-cleanup path). `override_during = plan` makes the
# mocked computed attributes (ARNs, the generated password) KNOWN at plan time so
# they can be asserted on. Requires Terraform >= 1.9.
#
#   cd providers/aws/modules/tenant
#   terraform init -backend=false -test-directory=tftests && terraform test -test-directory=tftests
#
# Lives in tftests/, NOT the default tests/: `terraform init` parses tests/*.tftest.hcl
# and Terraform 1.7 (the CI/CD pin) rejects `override_during`.
#
# UT-INFRA-130101..130115 (UT.md § AXI-1301). One behaviour per run, AAA:
# Arrange = variables/overrides, Act = plan, Assert = assert blocks.

mock_provider "aws" {
  override_during = plan

  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_data "aws_region" {
    defaults = { name = "eu-west-3" }
  }
  mock_resource "aws_kms_key" {
    defaults = {
      arn    = "arn:aws:kms:eu-west-3:123456789012:key/11111111-tenant-key"
      key_id = "11111111-tenant-key"
    }
  }
  mock_resource "aws_s3_bucket" {
    defaults = {
      id  = "axiome-test-tenant-acme-lab"
      arn = "arn:aws:s3:::axiome-test-tenant-acme-lab"
    }
  }
  mock_resource "aws_iam_role" {
    defaults = {
      id   = "axiome-test-tenant-acme-lab"
      arn  = "arn:aws:iam::123456789012:role/axiome-test-tenant-acme-lab"
      name = "axiome-test-tenant-acme-lab"
    }
  }
  mock_resource "aws_secretsmanager_secret" {
    defaults = {
      id  = "arn:aws:secretsmanager:eu-west-3:123456789012:secret:axiome-test/tenant/acme-lab/db-app-AbCdEf"
      arn = "arn:aws:secretsmanager:eu-west-3:123456789012:secret:axiome-test/tenant/acme-lab/db-app-AbCdEf"
    }
  }
}

mock_provider "random" {
  override_during = plan

  mock_resource "random_password" {
    defaults = { result = "MOCKPLAINTEXTDBPASSWORD0123456789" }
  }
}

mock_provider "postgresql" {
  override_during = plan
}

mock_provider "restapi" {
  override_during = plan
}

# The owner (migration) secret gets its own ARN so the IAM test can prove the
# runtime role is NOT granted it.
override_resource {
  target          = aws_secretsmanager_secret.db_owner
  override_during = plan
  values = {
    id  = "arn:aws:secretsmanager:eu-west-3:123456789012:secret:axiome-test/tenant/acme-lab/db-owner-ZyXwVu"
    arn = "arn:aws:secretsmanager:eu-west-3:123456789012:secret:axiome-test/tenant/acme-lab/db-owner-ZyXwVu"
  }
}

variables {
  naming_prefix   = "axiome-test"
  tenant_id       = "acme-lab"
  data_plane      = "dedicated"
  database_host   = "axiome-test-pg.abc123.eu-west-3.rds.amazonaws.com"
  organization_id = "org-acme"
  display_name    = "Acme Lab"
  contract_ref    = "contract-2026-001"
}

run "UT-INFRA-130101-one-tenant-plans-its-whole-data-plane-and-registry-row" {
  command = plan

  assert {
    condition     = aws_s3_bucket.tenant.bucket == "axiome-test-tenant-acme-lab"
    error_message = "per-tenant bucket not named <naming_prefix>-tenant-<tenant_id>"
  }
  assert {
    condition     = aws_iam_role.tenant.name == "axiome-test-tenant-acme-lab"
    error_message = "per-tenant IAM role not named <naming_prefix>-tenant-<tenant_id>"
  }
  assert {
    condition     = aws_kms_alias.tenant.name == "alias/axiome-test-tenant-acme-lab"
    error_message = "per-tenant CMK alias missing or misnamed"
  }
  assert {
    condition     = postgresql_database.tenant.name == "tenant_acme_lab" && postgresql_database.tenant.owner == "tenant_acme_lab_owner"
    error_message = "per-tenant database not planned on the shared instance with its owner role"
  }
  assert {
    condition     = postgresql_role.app.name == "tenant_acme_lab_app" && postgresql_role.owner.name == "tenant_acme_lab_owner"
    error_message = "per-tenant owner/app roles missing or misnamed"
  }
  assert {
    condition     = aws_secretsmanager_secret.db_app.name == "axiome-test/tenant/acme-lab/db-app" && aws_secretsmanager_secret.db_owner.name == "axiome-test/tenant/acme-lab/db-owner"
    error_message = "per-tenant credential secrets missing or misnamed"
  }
  assert {
    condition     = restapi_object.registry.object_id == "acme-lab"
    error_message = "registry row not planned for this tenant_id"
  }
}

run "UT-INFRA-130102-tenant-gets-its-own-cmk-no-shared-fallback" {
  command = plan

  assert {
    condition     = aws_kms_key.tenant.enable_key_rotation == true
    error_message = "per-tenant CMK must have rotation enabled (FR5)"
  }
  assert {
    condition     = one(one(aws_s3_bucket_server_side_encryption_configuration.tenant.rule).apply_server_side_encryption_by_default).sse_algorithm == "aws:kms"
    error_message = "tenant bucket must be SSE-KMS (no SSE-S3 fallback for a provisioned tenant)"
  }
  assert {
    condition     = one(one(aws_s3_bucket_server_side_encryption_configuration.tenant.rule).apply_server_side_encryption_by_default).kms_master_key_id == aws_kms_key.tenant.arn
    error_message = "tenant bucket must be encrypted with the tenant's OWN CMK"
  }
  assert {
    condition     = aws_secretsmanager_secret.db_app.kms_key_id == aws_kms_key.tenant.arn && aws_secretsmanager_secret.db_owner.kms_key_id == aws_kms_key.tenant.arn
    error_message = "tenant DB credential secrets must be encrypted with the tenant's own CMK"
  }
  assert {
    condition     = output.kms_key_ref == aws_kms_key.tenant.arn
    error_message = "kms_key_ref must be the ARN of the CMK created for this tenant"
  }
}

run "UT-INFRA-130103-iam-policy-has-no-wildcard-or-foreign-resource" {
  command = plan

  assert {
    condition = alltrue(flatten([
      for s in jsondecode(aws_iam_role_policy.tenant_s3.policy).Statement : [
        for r in s.Resource : r != "*" && (
          r == aws_s3_bucket.tenant.arn ||
          r == "${aws_s3_bucket.tenant.arn}/*" ||
          r == aws_kms_key.tenant.arn ||
          r == aws_secretsmanager_secret.db_app.arn
        )
      ]
    ]))
    error_message = "tenant IAM policy grants a wildcard or a resource outside this tenant's bucket/key/runtime secret"
  }
  assert {
    condition     = !strcontains(aws_iam_role_policy.tenant_s3.policy, aws_secretsmanager_secret.db_owner.arn)
    error_message = "tenant runtime role must NOT be able to read the database-owner (migration) secret"
  }
  assert {
    condition     = length(jsondecode(aws_iam_role_policy.tenant_s3.policy).Statement) == 4
    error_message = "unexpected number of statements in the tenant IAM policy"
  }
}

run "UT-INFRA-130104-db-credential-never-in-an-output-or-the-registry-row" {
  command = plan

  # Positive control: the generated password IS what gets written to Secrets
  # Manager, so the negative checks below are not latently green.
  assert {
    condition     = strcontains(aws_secretsmanager_secret_version.db_app.secret_string, "MOCKPLAINTEXTDBPASSWORD0123456789")
    error_message = "positive control failed: the runtime secret should hold the generated password"
  }
  assert {
    condition = alltrue([for v in [
      jsonencode(output.database_ref),
      jsonencode(output.registry_row),
      output.db_owner_secret_ref,
      output.db_app_role,
      output.db_owner_role,
      output.bucket_name,
      output.bucket_arn,
      output.role_arn,
      output.role_name,
      output.kms_key_ref,
      output.kms_key_alias,
      output.residency,
      output.data_plane,
    ] : !strcontains(v, "MOCKPLAINTEXTDBPASSWORD0123456789")])
    error_message = "a module output carries the plaintext DB password"
  }
  assert {
    condition     = !strcontains(restapi_object.registry.data, "MOCKPLAINTEXTDBPASSWORD0123456789")
    error_message = "the registry row carries the plaintext DB password (FR5: references only)"
  }
  assert {
    condition     = output.database_ref.secretRef == aws_secretsmanager_secret.db_app.arn
    error_message = "database_ref.secretRef must be the runtime secret's ARN"
  }
}

run "UT-INFRA-130105-registry-row-values-equal-module-outputs" {
  command = plan

  assert {
    condition     = jsondecode(restapi_object.registry.data).databaseRef == output.database_ref
    error_message = "registry databaseRef != module database_ref output"
  }
  assert {
    condition     = jsondecode(restapi_object.registry.data).bucketRef == output.bucket_name
    error_message = "registry bucketRef != module bucket_name output"
  }
  assert {
    condition     = jsondecode(restapi_object.registry.data).credentialRef == output.role_arn
    error_message = "registry credentialRef != module role_arn output"
  }
  assert {
    condition     = jsondecode(restapi_object.registry.data).kmsKeyRef == output.kms_key_ref
    error_message = "registry kmsKeyRef != module kms_key_ref output"
  }
  assert {
    condition     = jsondecode(restapi_object.registry.data).residency == output.residency && output.residency == "eu-west-3"
    error_message = "registry residency must be the effective (provider) region"
  }
  assert {
    condition = (
      jsondecode(restapi_object.registry.data).tenantId == "acme-lab" &&
      jsondecode(restapi_object.registry.data).organizationId == "org-acme" &&
      jsondecode(restapi_object.registry.data).displayName == "Acme Lab" &&
      jsondecode(restapi_object.registry.data).contractRef == "contract-2026-001"
    )
    error_message = "registry identity fields do not match the tenant declaration"
  }
  assert {
    condition     = jsondecode(restapi_object.registry.data) == output.registry_row
    error_message = "registry row written != registry_row output"
  }
  assert {
    condition     = !contains(keys(jsondecode(restapi_object.registry.data)), "status")
    error_message = "Terraform must never write the server-owned registry status"
  }
}

run "UT-INFRA-130106-shared-data-plane-publishes-no-pointers" {
  command = plan

  variables {
    data_plane = "shared"
  }

  assert {
    condition = (
      jsondecode(restapi_object.registry.data).databaseRef == null &&
      jsondecode(restapi_object.registry.data).bucketRef == null &&
      jsondecode(restapi_object.registry.data).credentialRef == null &&
      jsondecode(restapi_object.registry.data).kmsKeyRef == null
    )
    error_message = "data_plane = shared must publish none of the four data-plane pointers"
  }
  assert {
    condition     = jsondecode(restapi_object.registry.data).tenantId == "acme-lab"
    error_message = "the registry row must still be written for a shared-data-plane tenant"
  }
  assert {
    condition     = postgresql_database.tenant.name == "tenant_acme_lab" && output.database_ref.dbName == "tenant_acme_lab"
    error_message = "the dedicated data plane must still be provisioned (refs available as outputs) while unpublished"
  }
}

run "UT-INFRA-130107-registry-row-is-an-idempotent-upsert-never-a-delete" {
  command = plan

  assert {
    condition     = restapi_object.registry.create_method == "PUT" && restapi_object.registry.create_path == "/internal/tenant-registry/{id}"
    error_message = "registry create must be an idempotent PUT upsert keyed by tenant_id"
  }
  assert {
    condition     = restapi_object.registry.update_method == "PUT"
    error_message = "registry update must be a PUT"
  }
  assert {
    condition     = restapi_object.registry.destroy_method == "POST" && restapi_object.registry.destroy_path == "/internal/tenant-registry/{id}/offboard"
    error_message = "registry destroy must be the offboard transition, never an HTTP DELETE of the row"
  }
  assert {
    condition     = contains(restapi_object.registry.ignore_changes_to, "status")
    error_message = "server-owned status must be excluded from drift"
  }
}

run "UT-INFRA-130108-organization-and-display-name-default-to-tenant-id" {
  command = plan

  variables {
    organization_id = ""
    display_name    = ""
    contract_ref    = ""
  }

  assert {
    condition = (
      jsondecode(restapi_object.registry.data).organizationId == "acme-lab" &&
      jsondecode(restapi_object.registry.data).displayName == "acme-lab" &&
      jsondecode(restapi_object.registry.data).contractRef == null
    )
    error_message = "empty organization_id/display_name must default to tenant_id and empty contract_ref to null"
  }
}

run "UT-INFRA-130109-foreign-residency-is-refused" {
  command = plan

  variables {
    residency = "us-east-1"
  }

  expect_failures = [aws_kms_key.tenant]
}

run "UT-INFRA-130110-missing-shared-rds-host-is-refused" {
  command = plan

  variables {
    database_host = ""
  }

  expect_failures = [aws_kms_key.tenant]
}

run "UT-INFRA-130111-data-plane-must-be-stated-explicitly" {
  command = plan

  variables {
    data_plane = "maybe"
  }

  expect_failures = [var.data_plane]
}

run "UT-INFRA-130112-public-cannot-connect-and-app-role-is-dml-only" {
  command = plan

  assert {
    condition     = postgresql_grant.revoke_public.role == "public" && postgresql_grant.revoke_public.object_type == "database" && length(postgresql_grant.revoke_public.privileges) == 0
    error_message = "PUBLIC's default CONNECT on the tenant database must be revoked"
  }
  assert {
    condition     = postgresql_grant.app_connect.role == "tenant_acme_lab_app" && toset(postgresql_grant.app_connect.privileges) == toset(["CONNECT"])
    error_message = "the app role must get CONNECT (only) on its own database"
  }
  assert {
    condition     = toset(postgresql_default_privileges.app_tables.privileges) == toset(["SELECT", "INSERT", "UPDATE", "DELETE"])
    error_message = "the app role's table privileges must be DML only"
  }
  assert {
    condition = alltrue([for r in [postgresql_role.app, postgresql_role.owner] :
    !r.superuser && !r.create_database && !r.create_role && !r.replication])
    error_message = "tenant roles must not be superuser / CREATEDB / CREATEROLE / REPLICATION"
  }
}

run "UT-INFRA-130113-tenant-id-too-long-for-a-postgres-identifier-is-refused" {
  command = plan

  # Bucket/role name fits (2 + 8 + 53 = 63) but tenant_<id>_owner would be 66
  # characters — Postgres would silently truncate it to 63, so refuse instead.
  variables {
    naming_prefix = "ax"
    tenant_id     = "a2345678901234567890123456789012345678901234567890123"
  }

  expect_failures = [aws_kms_key.tenant]
}
