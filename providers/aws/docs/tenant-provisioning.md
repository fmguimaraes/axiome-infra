# Tenant provisioning — Terraform `tenant` module (Design A)

AXI-1301 · epic AXI-1292 (Tenant Segregation Phase 2) · SI-041 · FR18, FR19 · AC9 ·
NFR6/AC15. Requirement text: `axiome-docs/05 - product/features/IN-PROGRESS-Tenant-Segregation.md`.

`providers/aws/modules/tenant` turns one tenant declaration into that tenant's
complete data plane **and** its Tenant Registry row, in one `terraform apply`.

```hcl
# environments/<env>/terraform.tfvars
tenants = [{
  tenant_id    = "f371ce3f-86ca-40de-9242-5b2aeed7d068" # MIPP
  data_plane   = "shared"                               # REQUIRED: "shared" | "dedicated"
  display_name = "MIPP"
  contract_ref = "..."                                  # optional (FR18)
  # organization_id defaults to tenant_id; residency defaults to the provider region
}]
```

The **merge** of that tfvars change is the human consent gate (§13.7). Nothing is
self-serve.

## What one tenant gets

| # | Resource | Name | Why |
|---|----------|------|-----|
| 1 | `aws_kms_key` + alias, rotation on, 30-day deletion window | `alias/<prefix>-tenant-<id>` | Per-tenant CMK by construction (FR18, NFR2, Phase 1 debt #2). The AXI-1297 shared-CMK fallback is gone. |
| 2 | S3 bucket: versioned, public access blocked, SSE-KMS with (1) | `<prefix>-tenant-<id>` | FR10 (unchanged from AXI-1298, except the key is now the tenant's own). |
| 3 | Postgres database on the **shared** RDS instance, owned by `tenant_<id>_owner` | `tenant_<id>` | FR7, topology §7.2/§9.1 |
| 3 | Runtime role `tenant_<id>_app`: CONNECT on its DB only, DML via default privileges | | FR8/FR9: no all-database role |
| 3 | `REVOKE ALL ON DATABASE tenant_<id> FROM PUBLIC` | | Stops any other login role on the shared instance (another tenant's included) from opening this DB. |
| 4 | Secrets Manager `…/db-app` (runtime) and `…/db-owner` (migration), encrypted with (1) | `<prefix>/tenant/<id>/db-*` | FR5: the registry gets refs, never passwords |
| 5 | IAM role + inline policy: this bucket, this key, the `db-app` secret | `<prefix>-tenant-<id>` | FR11/FR12. No `*` resource. The `db-owner` secret is not granted. |
| 6 | Tenant Registry row (`restapi_object`) written **last** | registry `tenant_id` | Design A (FR19) |

(`<id>` is `tenant_id` with `-` mapped to `_` in Postgres names.)

## Decisions

### D1 — How the registry row is written: control-plane upsert through `restapi_object`

These options were considered:

* **SQL into `control_plane_svc.tenant_registry`.** The `postgresql` provider has no
  row resource. That leaves `terraform_data` + `local-exec psql`, which gives no
  drift detection and no real resource state. It would also be a second writer
  that bypasses the control plane's invariants: the FR24 owner-of-record check, the
  FR5 `KeyReference` mirroring, Prisma's `@updatedAt`, and audit. **Rejected.**
* **A custom provider.** Too much for one table. **Rejected.**
* **The control plane's provisioner API through `Mastercard/restapi` `restapi_object` (~> 2.0).**
  **Chosen**, for these reasons:
  * **Create is an idempotent `PUT /internal/tenant-registry/{tenantId}`.** It
    adopts a row that already exists (for example MIPP, registered through the
    admin UI in Phase 1) and never returns 409.
  * **Read is a `GET` on every refresh.** restapi 2.x reverts remote changes to any
    field Terraform owns, so an out-of-band edit shows as drift in the next plan.
  * **Server-owned fields are excluded** through `ignore_changes_to`: `status`,
    `createdAt`, `updatedAt`.
  * **Destroy is not a DELETE.** See D3.

**Fields Terraform owns** (`local.registry_row`, also exposed as output
`registry_row` / root `tenant_registry_rows`):

* `tenantId`, `organizationId`, `displayName`, `residency`, `contractRef`
* the four data-plane pointers: `databaseRef` `{host, dbName, secretRef}`,
  `bucketRef`, `credentialRef`, `kmsKeyRef`

`databaseRef` uses the same shape as `TenantDatabaseRef` in `libs/contracts`.

**`status` is never written by Terraform.** The server creates the row as
`provisioning`, and the FR22 gate or the cutover advances it.

### D2 — The `data_plane` switch: who owns the routing pointer

The NFR6 transition rule (AXI-1302) is this:

* A tenant with **no `databaseRef`, or not `active`**, stays on the shared
  data-plane DB.
* A tenant with **`databaseRef` set and `active`** routes to its own DB.

MIPP is active today. If its registry row got a `databaseRef` before its carve-out,
MIPP would be routed to an **empty** database, which is an outage. The pointer
therefore needs exactly **one** owner. That owner is the tenant declaration:

* **`data_plane = "shared"`** writes the row with all four pointers set to null.
  The data plane is still fully provisioned, and its refs are available as outputs
  for AXI-1303/1304. The tenant keeps routing to the shared DB.
* **`data_plane = "dedicated"`** publishes all four pointers **together**. A
  consumer never sees a database pointer without the matching
  bucket/credential/key.

How each tenant uses it:

* **New tenants** start as `dedicated`. They have no shared data, and their status
  stays `provisioning` until activated.
* **A migrated tenant** (MIPP) is flipped `shared → dedicated` by its cutover
  (AXI-1304), after count parity (FR22). That flip is a reviewed tfvars change plus
  an apply.
* **Rollback** is the reverse flip: one line plus one apply. The pointers return to
  null and routing returns to the shared DB. No data moves.

The field has no default, so every declaration states it explicitly (UT-INFRA-130111/130124).

If the cutover tooling ever flips the pointer **directly** in the control plane (for
example an emergency rollback), the declaration must be updated before the next
apply. Otherwise that apply reverts the pointer. The plan shows this as drift on
`restapi_object.registry`, which is the intended tripwire.

### D3 — Destroy guard

`prevent_destroy = true` is set on every data-bearing object:

* the KMS key (deleting it crypto-shreds the bucket and the secrets)
* the bucket (`force_destroy` also stays false)
* the database
* its owner role
* the registry row

Any plan that removes a tenant from `var.tenants`, or would **replace** one of
those objects, therefore **fails at plan time**.

Both Postgres roles also set `skip_reassign_owned = true`, so a role removal can
never run `REASSIGN/DROP OWNED` as a side effect.

As defence in depth, the registry row's `destroy` call is
`POST /internal/tenant-registry/{id}/offboard`: a status transition to
`offboarding`. It never deletes the row and never touches data.

### D4 — DB credential handling

Generation and storage:

* `random_password` generates the two passwords (32 characters, alphanumeric).
* They are written into Secrets Manager under the tenant CMK, in the standard RDS
  secret JSON shape.
* `databaseRef.secretRef` is the runtime secret's ARN.

What never carries the password:

* any module or root **output** (UT-INFRA-130104, including a positive control that
  the secret does hold it)
* the registry row

What does: the passwords are in Terraform **state**. State is SSE-KMS encrypted in
S3, which is the same posture as the existing RDS master password and
`app_runtime` password.

Removing passwords from state requires write-only attributes:

* `ephemeral "random_password"`
* `postgresql_role.password_wo`
* `aws_secretsmanager_secret_version.secret_string_wo`

These need Terraform **>= 1.11**, but CI/CD pin 1.7 (follow-up F1).

**Why not RDS IAM auth?** It would remove passwords entirely: the per-tenant role
would get `rds-db:connect` and there would be no secret. It was not chosen because
it requires `iam_database_authentication_enabled` on the shared production
instance, and token-refreshing connection pools in AXI-1302. Recorded as option F2.

### D5 — Reaching the shared RDS instance and the control plane

The tenant database is created by the `cyrilgdn/postgresql` provider, configured in
the root with the RDS **master** credential. It is admin-only and is never handed to
a runtime. RDS has no API to create a database inside an instance, so a
SQL-speaking provider is the only declarative, drift-detecting option.

Both the RDS instance and the control plane are **private**. A GitHub-hosted
runner cannot reach them.

What does not need reachability:

* **The zero-tenant plan.** Both providers connect lazily. With
  `var.tenants = []` neither is ever contacted. This was verified with an
  unreachable host: the plan completes in under 1 s.
* **The first plan for a new tenant.** It is all creates, with nothing to refresh.

What does need reachability:

* **The apply.**
* **Every later plan.** Refreshing roles, the database, grants, and the registry
  row needs the network.

Until open decision **O1** is settled, run tenant applies from an operator shell
through SSM port-forwards and point the overrides at them:

* `tenant_db_admin_host` / `tenant_db_admin_port` (RDS)
* `control_plane_registry_url` (control plane)

### D6 — Provisioning order and "no orphan data plane"

The order follows §13.4: declare, then KMS, bucket, IAM, database and secrets, then
the registry row, then app migrations.

The row `depends_on` every data-plane resource:

* bucket encryption, versioning and public-access block
* the role policy
* both secret versions
* `REVOKE PUBLIC` and the app grants

The row is therefore written only once the data plane exists and is locked down.

Why an orphan data plane cannot happen:

* **Design B is avoided.** Its orphan was data-plane infra that no registry row
  pointed at and that nothing tracked, left behind if a separate CD seed step was
  skipped or failed.
* **Here, a partially failed apply leaves a tracked, unroutable data plane.** It
  is in the same state, keyed by `tenant_id`. It has no registry pointer, so
  nothing routes to it.
* **The next apply converges it.** There is no separate step to forget.

### D7 — Non-disruption (NFR6/AC15)

* **Default `tenants = []`.** The module plans zero instances
  (UT-INFRA-130120). The new providers are never contacted (D5). The guard
  `terraform_data.tenant_provisioning_preconditions` has `count = 0`.
* **A declared tenant is refused at plan time when its prerequisites are
  missing.** Refused cases:
  * no registry URL or token (UT-INFRA-130122)
  * no shared RDS instance (UT-INFRA-130110)
  * a foreign residency (UT-INFRA-130109)
  * an over-long id (UT-INFRA-130113)

  Each refusal fails the plan, so nothing is created.
* **`var.tenant_kms_key_arns` (AXI-1297) is kept declared but must be empty.** A
  value is refused rather than silently ignored (UT-INFRA-130123). It was never set
  in any tfvars.
* **This is a read-only dry-run of a tightened check.** Not applicable: this story
  adds no request-path refusal.

## Control-plane contract (needed in axiome-back — not built by AXI-1301)

The control plane already serves HTTP on `CONTROL_PLANE_SERVICE_PORT` (3005) next
to RMQ. Add an **internal provisioner controller**. It is not proxied by the
gateway and not internet-exposed:

| Method & path | Behaviour |
|---|---|
| `PUT /internal/tenant-registry/:tenantId` | **Idempotent upsert.** The body is the Terraform-owned field set above, with `tenantId` matching the path. The four pointer fields are explicitly nullable: JSON `null` clears the field. That is full-replace semantics for Terraform-owned fields, required for the `shared` flip. **Absent row:** create it with `status = provisioning`. **Present row:** update the Terraform-owned fields and never change `status`. **Status codes:** 404 if `organizationId` is unknown (FR24, same as `create`); 409 if the row exists with a different `organizationId` (the owner of record is immutable). **KeyReference:** when `kmsKeyRef` is non-null and differs from the current active `tenant_data` KeyReference, rotate it (retire the old one, insert the new active one, FR5). **Response:** the full row as JSON (`write_returns_object`). |
| `GET /internal/tenant-registry/:tenantId` | The full row (including `status`, `createdAt`, `updatedAt`), or 404 when absent. restapi then drops the row from state, and the next plan shows it as a visible create: a re-PUT of the same Terraform-owned values, never silent. |
| `POST /internal/tenant-registry/:tenantId/offboard` | Sets `status = offboarding`. Never deletes the row, never clears pointers. Returns 200 or 204. |

Auth uses a **dedicated provisioner credential**: `Authorization: Bearer <token>`,
checked against a hashed secret from the control plane's env/SSM. Scope:

* It authorizes **only** these three routes.
* It is not a user JWT and carries no tenant scope.

On the Terraform side it is `var.control_plane_provisioner_token`, which is
sensitive and supplied as `TF_VAR_…`.

Whether the provisioner may set `databaseRef` on an `active` row is deliberately
**not** policed server-side. The `data_plane` declaration is the single owner (D2).
The plan review in the checklist below is the guard.

## Apply-in-staging checklist (owner act — agents never apply)

Run this in **staging** first. Production follows the same steps.

1. **Preflight.**
   * The control plane is deployed, its provisioner routes exist, and the
     provisioner token is in SSM.
   * The tenant's organization exists in the control plane (FR24; otherwise the
     row write returns 404 at the end of the apply).
   * The Terraform IAM user may manage KMS, Secrets Manager, IAM and S3 for the
     `<prefix>-tenant-*` / `<prefix>/tenant/*` names (README §0.6).
2. **Tunnel.** Open SSM port-forwards from the operator shell:
   * to the RDS endpoint, for example `127.0.0.1:15432`
   * to the control plane, for example `127.0.0.1:13005`

   Export:
   * `TF_VAR_tenant_db_admin_host=127.0.0.1`
   * `TF_VAR_tenant_db_admin_port=15432`
   * `TF_VAR_control_plane_registry_url=http://127.0.0.1:13005`
   * `TF_VAR_control_plane_provisioner_token=…`
3. **Declare.** A PR adds the tenant to `environments/staging/terraform.tfvars`
   with an explicit `data_plane`. Use `shared` for a tenant that already has live
   data on the shared DB, `dedicated` for a new one. The merge is the consent.
4. **Plan review.** `make plan ENV=staging`. Expect only creates, all under
   `module.tenant["<id>"]`:
   * KMS key + alias
   * the bucket and its 3–4 config resources
   * 2 Postgres roles, the database, 2 grants, 3 default-privilege resources
   * 2 secrets + 2 versions
   * the IAM role + policy
   * the `restapi_object.registry` row
   * plus `terraform_data.tenant_provisioning_preconditions[0]`

   Then check:
   * **Zero changes outside the tenant.**
   * **The row's `data`** shows the four pointers as `null` (`shared`) or set
     (`dedicated`), and no `status`.
   * **Stop on any `destroy` or `replace`.**
5. **Apply.** `make apply ENV=staging`.
6. **Verify the registry row.**
   * `GET /internal/tenant-registry/<id>`: `status = provisioning` (new row) or the
     prior status (adopted row).
   * The pointers equal `terraform output -json tenant_registry_rows`.
   * No password anywhere in the row.
   * A `tenant_data` KeyReference row with the CMK ARN exists when `dedicated`.
7. **Verify isolation.**
   * Connecting as `tenant_<id>_app`, with the credential read from the `db-app`
     secret by assuming the tenant role, to `tenant_<id>` succeeds. `CREATE TABLE`
     is refused.
   * The same role connecting to the shared `axiome` DB, or to another tenant's DB,
     is refused (`permission denied for database`).
     **Note:** the shared `axiome` DB still grants CONNECT to PUBLIC today (F3).
   * Assuming the tenant IAM role:
     * cannot read another tenant's or a platform bucket (`AccessDenied`)
     * cannot read the `db-owner` secret
     * can read/write its own bucket (SSE-KMS with the tenant key)
8. **Drift check.**
   * Edit `displayName` on the row out of band. The next plan shows drift on
     `restapi_object.registry` and the apply reverts it.
   * Edit `status` out of band. The next plan shows **no** drift.
9. **Rehearse rollback** (see below). Flip `data_plane` and apply. Confirm the
   pointers are null, the data plane is intact, and nothing was destroyed. Then
   flip back.
10. **Non-disruption.**
    * The production smoke check stays green.
    * A plan of an environment with `tenants = []` shows no changes from this
      module.

## Rollback & offboarding (AC15 — no data loss)

**Cutover rollback (one step).** Set the tenant's `data_plane` to `"shared"` and
apply. All four pointers return to null and routing returns to the shared
data-plane DB (NFR6 transition rule). Nothing is destroyed. The dedicated database,
bucket and key remain for the next attempt.

**Reverting the provisioning PR** (removing the tenant from `var.tenants`). The
plan **fails** on `prevent_destroy`. That is the guard. To stop managing a tenant
**without deleting anything**:

1. Run `terraform state rm 'module.tenant["<id>"]'`. This is an owner act. It
   forgets the resources but leaves them all in place. (Terraform 1.7 `removed`
   blocks cannot target a single `for_each` key.)
2. Remove the declaration and confirm the plan shows no changes.
3. Optionally `POST …/offboard` to mark the row `offboarding`. The row and the data
   both survive.

Re-adopting the tenant later uses `terraform import`, or a re-declare: the PUT
upsert adopts the row, and the AWS/Postgres objects are imported by name.

**Offboarding with data deletion** (NFR4, contract end) is **not** a Terraform
plan. It is a separate, explicit procedure:

1. Export/snapshot the tenant database and bucket.
2. Set status `offboarding`.
3. Once the retention period is confirmed: drop the database, empty the bucket,
   and schedule key deletion (30-day window). These are manual and reviewed.
4. `terraform state rm`.

No routine apply can ever do this.

## Tests

```bash
cd providers/aws/modules/tenant && terraform init -backend=false -test-directory=tftests && terraform test -test-directory=tftests   # UT-INFRA-130101..130113
cd providers/aws                && terraform init -backend=false -test-directory=tftests && terraform test -test-directory=tftests   # UT-INFRA-130120..130124
# or: make -C providers/aws tf-test
```

The tests are offline: `mock_provider` for every provider, `command = plan` only,
and nothing is created. They need Terraform >= 1.9 (`override_during`).

The test files live in **`tftests/`, not the default `tests/`.** terraform-cd runs
`terraform init` in `providers/aws` with Terraform **1.7**, and 1.7 parses
`tests/*.tftest.hcl` during init and rejects `override_during`. In `tests/`, the
files would break every production plan and apply. This was verified with
Terraform 1.7.5. CI does
not run them yet (F4).

## Design B — optional dedicated single-tenant isolation cell (AXI-1308, FR19/AC3)

Design A (above) always provisions a tenant's database on the **shared** RDS
instance (`var.database_host`, `module.database_rds`), whether or not its registry
row publishes the pointers. Some regulated or high-value tenants need more: their
**own** RDS instance, with no shared-instance blast radius at all. That is Design B,
and it is **optional / as-needed** (epic AXI-1293 Phase 3) — most tenants never use
it.

### How a dedicated cell is requested: registry field → Terraform target

There is **no runtime toggle**. A dedicated cell is requested the same way every
other tenant change is: a reviewed **Terraform code change**, merged — the merge is
the consent gate (§13.7), same as Design A.

1. **Declare it.** Add one object to `var.dedicated_cell_tenant` in the
   environment's `terraform.tfvars` (`environments/<env>/terraform.tfvars`):

   ```hcl
   dedicated_cell_tenant = {
     tenant_id = "regulated-tenant-slug" # must NOT also appear in var.tenants
     # organization_id / display_name / contract_ref / residency: same meaning
     # as modules/tenant (empty = sensible default). Sizing: instance_class,
     # allocated_storage, max_allocated_storage, multi_az, backup_retention_days.
   }
   ```

   `var.dedicated_cell_tenant` is a **single optional object**, not a list, by
   design: Terraform providers cannot be parameterized dynamically per `for_each`
   key (see "Why one block, not a loop" below), so each simultaneous dedicated cell
   needs its own literal provider-alias + module block in `main.tf` — a second cell
   in the same environment is a reviewable code change (duplicate the three blocks
   under a new local name), not a tfvars-only change. One cell per environment
   covers every case to date.

2. **What gets provisioned, in one apply:**
   * `module.tenant_dedicated_cell_rds` (`modules/tenant-dedicated-instance`) — a
     single-tenant `aws_db_instance` on the platform's private subnets, encrypted
     with the **platform** CMK (`module.kms`), sized independently of the shared
     instance (defaults: `db.t3.micro`, 20→100 GiB, single-AZ, 7-day backups —
     override per declaration).
   * An aliased `postgresql` provider (`postgresql.dedicated_cell`) pointed at that
     instance's endpoint — a second, explicit provider configuration, never the
     default `postgresql` provider that Design A tenants use against the shared
     instance.
   * `module "tenant_dedicated_cell"` — **the SAME `modules/tenant` used by every
     Design-A tenant, unchanged**, instantiated once more with
     `providers = { postgresql = postgresql.dedicated_cell }`,
     `database_host`/`database_port` pointed at the dedicated instance instead of
     the shared one, and `data_plane` forced to `"dedicated"` (a Design-B cell has
     no shared-instance fallback to protect, so there is nothing for `"shared"` to
     mean here). Every other Design-A guarantee — per-tenant CMK, bucket, IAM role,
     least-privilege DB roles, PUBLIC-CONNECT revoke, the Tenant Registry
     idempotent-upsert row, `prevent_destroy` on every data-bearing resource — holds
     identically, because it is literally the same module code.

   This is the "registry/Terraform target change, not a re-architecture" the epic
   calls for: Design B is a new **target** (where the tenant's database lives), not
   a new **mechanism** (how a tenant's data plane and registry row are built).

   **Tunnel for the dedicated instance.** Like the shared RDS instance, the
   dedicated instance sits in the private data-tier subnets — there is no public
   route to it. The `postgresql.dedicated_cell` provider alias has its own
   tunnel-override pair, `var.dedicated_cell_db_admin_host` /
   `dedicated_cell_db_admin_port`, parallel to Design A's `tenant_db_admin_host` /
   `tenant_db_admin_port`. **Running an apply without this tunnel open is not a
   slower path to the same result — it fails destructively:** the dedicated
   `aws_db_instance` is created first (it carries `prevent_destroy`, so it is NOT
   a one-command cleanup), and only then does the apply try to reach it directly
   over its private endpoint to provision the tenant database/roles and fail,
   leaving a half-provisioned cell. The dedicated instance does not exist yet on
   the first apply, so its tunnel can only be opened against it once the
   instance itself is up — on the first apply for a new cell, apply in two
   passes:
   * **(a)** `terraform apply -target=module.tenant_dedicated_cell_rds` — this
     creates only the RDS instance (no tunnel needed yet, since AWS API calls
     create it, not the `postgresql` provider). An untargeted first apply would
     also create the tenant's KMS key, bucket, IAM role and secrets (all
     `prevent_destroy`) before failing at the postgresql step — recoverable, but
     exactly the half-provisioned state this note exists to avoid.
   * **(b)** open a second SSM port-forward to the dedicated instance's endpoint
     (distinct from the shared-instance tunnel in step 2 of the checklist above,
     e.g. `127.0.0.1:15433`), export:
     * `TF_VAR_dedicated_cell_db_admin_host=127.0.0.1`
     * `TF_VAR_dedicated_cell_db_admin_port=15433`

     then run a full `terraform apply` to provision the tenant database/roles on
     it.

   Once a cell exists, every later plan or apply in that environment needs both
   tunnels open, because refresh contacts the dedicated instance too.

3. **Plan review, apply, verify, rollback.** Same checklist as Design A (§ above),
   with two differences: the plan additionally shows
   `module.tenant_dedicated_cell_rds[0]`'s instance/subnet-group creates, and there
   is no `data_plane` rollback flip — removing a dedicated cell follows the same
   `prevent_destroy` + `terraform state rm` + explicit offboarding procedure as any
   other data-bearing tenant resource (§ Rollback & offboarding), not a one-line
   flip, because its data lives on infrastructure that has no "shared" mode to fall
   back to.

### Why one block, not a loop over a list

A `for_each`/`count` module block can forward an **explicit, statically-aliased**
provider configuration (`providers = { postgresql = postgresql.some_alias }`), but
Terraform cannot synthesize a *new* provider alias per loop key — every alias must
be declared by name in the configuration, independent of how many tenants end up
using it. Design A's shared-instance tenants avoid this entirely: they all share
the ONE default `postgresql` provider, so `for_each` over `var.tenants` works.
Design B tenants each need their OWN instance and therefore their own provider
configuration, so each one is a named block, not a loop iteration. This is a
Terraform language constraint, not a design preference, and is unlikely to change
before HCP Terraform's (still experimental) dynamic-provider-instances feature
reaches this codebase's pinned Terraform version (CI/CD pin 1.7; module tests need
>= 1.9).

### Tests

```bash
cd providers/aws/modules/tenant-dedicated-instance && terraform init -backend=false -test-directory=tftests && terraform test -test-directory=tftests   # UT-INFRA-130801..130806
cd providers/aws                                    && terraform init -backend=false -test-directory=tftests && terraform test -test-directory=tftests   # UT-INFRA-130807..130811 (dedicated_cell.tftest.hcl), plus 130120..130124 unaffected
```

Same offline shape as Design A's tests: every provider is `mock_provider`, every
run is `command = plan`, nothing is created. `terraform fmt`/`validate`/`plan`
against a local/mocked backend only — **no `apply`**; applying a dedicated cell is
strictly an owner act, run from the staging/production checklist above.

## Open items / follow-ups

* **O1 (owner).** Where tenant applies run. Today it is an operator shell through
  SSM tunnels. Options:
  * a self-hosted runner in the VPC
  * splitting tenants into their own Terraform root/state, so the platform CD on
    GitHub runners never needs private reachability
  * accepting operator-run applies only

  Until this is decided, a non-empty `var.tenants` makes CD plans from GitHub
  runners fail on refresh, so **declare a tenant only together with this
  decision**.
* **O2 (owner).** Confluence 180748289 §7.2/§13 (§13.4 order, §13.6 Design A,
  §13.10) could not be accessed from this story. Reconcile the module contract
  (`tenant_id`/`region`/`contract_ref` inputs, the row field set) against it.
* **F1.** Move to write-only passwords (D4) once CI/CD run Terraform >= 1.11.
* **F2.** RDS IAM database auth as a password-free alternative (D4). This needs
  AXI-1302 pool support.
* **F3.** `REVOKE CONNECT ON DATABASE axiome FROM PUBLIC` on the shared data-plane
  DB, so tenant roles cannot open it. This is a tightened check, so do it as a
  dry-run first (NFR6): list the roles relying on PUBLIC CONNECT.
* **F4.** Add `terraform test` for `providers/aws` and `modules/tenant` to
  `terraform-ci.yml`. CI currently validates only the repo-root Scaleway config,
  and its TF 1.7 pin is below the tests' 1.9.
* **F5.** Grant the data-plane host role `sts:AssumeRole` on the tenant roles, so
  the app can read a tenant's `db-app` secret (AXI-1302/AXI-2728). The tenant role
  already trusts the EC2 instance role.
