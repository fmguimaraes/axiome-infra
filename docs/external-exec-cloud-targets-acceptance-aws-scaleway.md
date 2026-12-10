# External execution — AWS and Scaleway cloud targets: provisioning + the per-target acceptance checks (AXI-2979, Area L)

Scope: the `aws` and `scaleway` `Fleet` adapters (FR116, FR117), their
Terraform modules (FR119), and the marked per-target acceptance checks
(NFR20, AC44). Companion to
[`external-exec-on-prem-install.md`](external-exec-on-prem-install.md) (the
`static` target) — read that first for the worker-host contract every
target shares (no second worker package, no second platform process on the
host, FR108/FR109).

**This story (AXI-2979) was developed, reviewed and unit-tested with every
cloud call faked at the boundary.** Nothing here was run against a real AWS
account or a real Scaleway project — no `terraform apply`, no `terraform
plan` with live credentials, no AWS/Scaleway API call. The checks below are
written for the operator who runs this release against the real target
before AC44 can be marked passed for it.

## 1. What Terraform provisions, per target

| | AWS (`providers/aws/modules/worker-fleet`) | Scaleway (`providers/scaleway/modules/worker-fleet`) |
|---|---|---|
| Network isolation (FR118) | Dedicated subnet(s) with a route table carrying **only** the implicit VPC-local route, plus an S3 gateway endpoint — no `aws_route` to an internet gateway or a NAT gateway | Attached only to the given Private Network id; `dynamic_ip_required = false` (no public IP) |
| Egress limited to FR42 destinations | `aws_security_group` with one `aws_vpc_security_group_egress_rule` per destination, no catch-all, no ingress rule | `scaleway_instance_security_group` with `outbound_default_policy = "drop"` and one `outbound_rule` per destination, no ingress rule — attached to every created server by the adapter (`create_host` sends the SG's id as `CreateServerRequest.security_group`; review round 1, B1) |
| Private network attachment (FR118) | The launch template's `network_interfaces` fixes the subnet directly | The adapter attaches a Private NIC to the configured Private Network via a SEPARATE call, `POST .../servers/{id}/private_nics`, right after `create_host`'s `POST /servers` — `CreateServerRequest` has no `private_network` field at all; a server that never gets this NIC has no connectivity whatsoever (review round 1, B1) |
| Metadata hardening (FR118) | Launch template `metadata_options { http_tokens = "required", http_put_response_hop_limit = 1 }` | No public IP; the host's own `nftables-allowlist.sh` table (installed by the shared cloud-init, now also dropping `169.254.42.42/32`, Scaleway's metadata address — review round 1) drops it for the HOST's own processes. A client container is additionally and independently unreachable from it because it always runs with `docker run --network none` (FR49) — that is a property of the container, not a cloud network control, and holds regardless of either of the above. |
| Fleet create/destroy primitive (FR116, FR117) | One `aws_launch_template` + `aws_autoscaling_group` per `(pool, host_class)`; the `AwsFleetAdapter` calls `ec2:RunInstances`/`TerminateInstances` directly against the launch template (no top-level `SubnetId`/`SecurityGroupIds` — the launch template's own `network_interfaces` already fixes both; repeating either is what real EC2 rejects with `InvalidParameterCombination`, review round 1, B2). `destroy_host` describes the instance first and refuses one not tagged `axiome:managed-by`; `list_hosts` paginates. | No Scaleway resource to attach it to ahead of time; the `ScalewayFleetAdapter` calls the Instances API's `POST /servers` directly, attaches the security group and the Private NIC, then pushes the SAME rendered cloud-init as `PUT .../user_data/cloud-init`. Both adapters map a provider auth/permission refusal (`ClientError` code `UnauthorizedOperation`/`OperationNotPermitted` on AWS; HTTP 401/403 on Scaleway) to `FleetOperationRefused`, consistent with the port contract. |
| Worker package (NFR22) | `worker-init.sh.tftpl` (byte-identical to the Scaleway copy) installs Docker + `nftables`, applies the allowlist, and runs `worker_image_ref` (pinned by digest) as a systemd-managed container with the host's Docker socket mounted, **on `--network host`** — Docker's default bridge forwards a container's egress through Docker's own FORWARD chain, which the `axiome_worker_egress` nftables table (hooked on `input`/`output` only) never sees; `--network host` puts the worker's own sockets on the host namespace, where the table actually filters them (review round 1). It opens no inbound port (FR98 — the worker only claims/heartbeats outbound). | Same template, same script |

**How each adapter/Terraform field was checked without calling the real API** (review round 1 requirement): AWS requests/responses are validated by `botocore.stub.Stubber` against a REAL `boto3.client('ec2', ...)` with dummy credentials — `Stubber` rejects any request parameter the EC2 service model does not declare and any response shape it does not allow, which is how the removed top-level `SubnetId` (B2) is now caught by a test rather than only by a real `InvalidParameterCombination`. Scaleway has no equivalent library validator reachable offline, so every field the adapter sends/reads was checked by hand against the Scaleway Python SDK's typed models — package `scaleway`, installed dev-only into the bio-compute worktree's `.venv` to read `scaleway.instance.v1.types.CreateServerRequest` (confirms `security_group: Optional[str]`, confirms NO `private_network` field) and `CreatePrivateNICRequest`/`scaleway.instance.v1.api.create_private_nic` (confirms the `POST .../private_nics` route and its `private_network_id` body field) and `ServerState` (confirms a freshly created server reports `stopped`, never `starting`) — never imported by `src/fleet/scaleway.py` itself, never a runtime dependency. The bio-compute Scaleway test fixture (`tests/test_fleet/test_scaleway_adapter.py::_FakeInstancesApi`) now asserts these same shapes itself, so a future regression fails there too.

Both Terraform modules are **not yet wired into the live root
`providers/aws/main.tf` / `providers/scaleway/main.tf`**: several of their
required inputs (a deployed registry endpoint reachable from a worker host,
a RabbitMQ endpoint reachable from a worker host, worker identity secrets)
do not exist yet in either deployed stack — Area E has so far built only
the local/on-prem `external-exec` profile. Wiring a `module "worker_fleet"`
block (gated by a new `var.enable_worker_fleet`, default `false`, mirroring
`var.use_ec2_compute`) is a few lines once those values exist; this story
deliberately did not fabricate placeholder production endpoints to force an
early wire-up.

## 2. What ran here (no cloud, no credentials)

- `terraform fmt -check -recursive` on both modules: clean.
- `terraform init -backend=false` + `terraform validate` on both modules
  standalone (a throwaway `required_providers` block, removed after): both
  **Success! The configuration is valid.**
- `axiome-bio-compute`: `AwsFleetAdapter`/`ScalewayFleetAdapter` unit tests
  against a fake `boto3` EC2 client and a fake Scaleway HTTP transport
  (`tests/test_fleet/test_aws_adapter.py`, `test_scaleway_adapter.py`,
  `test_import_boundary.py`) — see that repo's UT.md.
- **Not run, and not runnable here**: `terraform plan`/`apply` against a
  real account, the EC2/Scaleway API calls themselves, the live network
  check, the live IMDSv2/metadata check. These are the operator steps below.

## 3. Operator runbook — per-target acceptance check (NFR20, AC44)

Run once per target, before a release reaches it. Each step is one marked
check; record the result against the Jira story/epic.

1. **Terraform plans and applies.**
   `cd providers/<aws|scaleway> && terraform init && terraform plan
   -target=module.worker_fleet` (once wired, §1) against a real,
   least-privilege account/project. Review the plan; `terraform apply`.
2. **Fleet create and destroy.** From a host with the real credentials and
   network reach, instantiate the adapter directly and round-trip one host:
   ```python
   from src.fleet.aws import AwsFleetAdapter
   from src.fleet.port import Pool
   fleet = AwsFleetAdapter(launch_template_ids={(Pool.CPU, "<host_class>"): "<lt-id>"}, max_capacity={...})
   host = fleet.create_host(Pool.CPU, "<host_class>")
   assert fleet.list_hosts(Pool.CPU)  # the host appears, state PENDING/RUNNING
   fleet.destroy_host(host.host_id)
   ```
   Scaleway: `from src.fleet.scaleway import ScalewayFleetAdapter`, construct
   with `security_group_id`/`private_network_id` from the Terraform module's
   outputs, then the same `create_host`/`list_hosts`/`destroy_host`
   round-trip. **Also check** (new in review round 1): the created server's
   `GET /servers/{id}/private_nics` shows exactly one NIC on the configured
   Private Network, and its security group id matches the Terraform output
   — a server missing either is reachable by nothing (no NIC) or by
   whatever the project default security group allows (no SG), not by this
   module's intended network.
3. **Network has no internet route (FR118, NFR3).**
   AWS: `aws ec2 describe-route-tables --route-table-ids <worker_route_table_id>`
   — confirm no route with `DestinationCidrBlock=0.0.0.0/0`.
   Scaleway: confirm the created server has no `public_ip` attribute set.
4. **Metadata hardening (FR118).**
   AWS: `aws ec2 describe-instances --instance-ids <id> --query
   'Reservations[].Instances[].MetadataOptions'` — `HttpTokens=required`,
   `HttpPutResponseHopLimit=1`.
   Scaleway: from inside a client container started on the host (never the
   host shell), confirm `curl --max-time 2 http://169.254.42.42/` fails —
   this already holds by construction (`--network none`, FR49); this step
   only re-confirms it on the real host.
5. **Live egress probe (NFR3).** From the worker host, `curl` a public
   address (e.g. `1.1.1.1:443`) and confirm it fails; confirm a request to
   each FR42 destination succeeds.
6. **Worker package digest (NFR22).** Confirm the running worker container's
   image digest equals the one in `worker_image_ref`, and equals the digest
   the local-profile acceptance run used.
7. **Key-provider wrap/unwrap**, if the signing key or client-key adapter
   for this target is wired: run the existing `KeyProvider` acceptance
   check (`src/envelope/adapters`, AXI-2968's own runbook) against the real
   KMS/Key Manager for this account/project.

8. **Worker container egress is actually filtered (review round 1).** From
   the worker host, confirm `docker inspect axiome-worker` shows
   `NetworkMode: host`, and that a probe FROM THE WORKER CONTAINER to a
   non-allowlisted public address fails the same way a host-level probe
   does (step 5) — this is the regression step 5 alone would not have
   caught before `--network host` was added, since the old bridge-mode
   worker container's egress bypassed the host's `output`-hooked nftables
   table entirely.

Record each step's result (pass/fail, timestamp, account/project) on the
story. A step that cannot run (e.g. no live account available yet) is
recorded as **not run**, never as passed.

## 4. Known follow-up — bootstrap secrets in user_data (not fixed by this story)

`WORKER_SECRET`, `WORKER_AMQP_URL` and the registry pull token are rendered
into the cloud-init/user_data script both Terraform modules build. That
script is readable by anyone who can call `DescribeLaunchTemplateVersions`
(AWS) or `GetServer` (Scaleway) for the account/project — a broader
audience than "whoever can SSH into the worker host." Nothing in the script
LOGS these values (they are written straight to `/etc/axiome/worker.env`
via a heredoc, never to stdout, which is the only thing `$LOG`/`tee`
captures), so this is an at-rest exposure in the launch config, not a live
leak. The fix is to source them from the instance's own role/identity plus
a secrets-manager read at boot (AWS: Secrets Manager + the instance
profile; Scaleway: Secret Manager + an IAM application) instead of
Terraform variables baked into user_data — out of scope for this story
(same defect class as AXI-2968's `EnvSecretResolver` gap, already named in
that story's handoff); flag it again at the next story that touches worker
bootstrap or secret delivery for either cloud target.
