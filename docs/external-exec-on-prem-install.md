# External execution — on-prem worker install (AXI-2965, FR108)

Scope: installing a **worker host** on a client's own Linux server, for the
`ext.*` client-operation execution stack (epic AXI-2957). The platform
(backend, bio-compute, frontend) runs as it does today — this guide covers
only the dedicated worker host(s) the `static` fleet adapter lists.

## 1. What a worker host is, and is not

A worker host runs **nothing else**. In production configuration a worker
refuses to start if the Docker engine it controls runs any platform
container (FR109, EC44) — that check exists only to stop an accidental
dev-shaped deployment in production, not to be worked around.

## 2. Prerequisites on the worker host

- A Linux host with Docker installed.
- CPU pool: the gVisor runtime (`runsc`) registered with Docker (FR43).
- GPU pool: the NVIDIA Container Toolkit / `nvidia-container-runtime` (FR43).
- `nftables` available (the egress allowlist, FR42).
- Outbound HTTPS/AMQP reachability to the five destinations below. **Nothing
  else** — this is the exact list the client's own perimeter firewall must
  allow, matching the host's own nftables allowlist (FR108):

  | Destination | Port | Why |
  |---|---|---|
  | RabbitMQ (platform host) | 5672 | job queue consume (FR41) |
  | bio-compute (platform host) | its configured port | claim, heartbeat, report (FR95, FR96) |
  | Object storage (S3-API endpoint) | 443/9000 | presigned GET/PUT (stage-in/out) |
  | Axiome registry | its configured port | pull images by digest (FR99) |
  | Key provider (Vault Transit) | 8200 | envelope key unwrap, signature verification key |

  Plus the DNS resolver needed to reach the above by name. Nothing else is
  reachable: the host's own nftables egress allowlist (FR42) drops every
  other destination, including the link-local instance-metadata address.

## 3. Install steps

1. Install Docker, `runsc` (CPU) or the NVIDIA container runtime (GPU).
2. Copy `scripts/external-exec/nftables-allowlist.sh` to the host and apply
   it with the five destinations above:
   `nftables-allowlist.sh apply rabbitmq.example.com:5672 biocompute.example.com:8000 ...`
3. Verify: `nftables-allowlist.sh check` must print `ACTIVE`; a probe to any
   address outside the list must fail.
4. Register the host with a system administrator's one-time enrolment token
   (FR97 — issued by F3, not yet built; placeholder until then) and add it
   to the `static` fleet's configured host list (pool, host class).
5. Run the worker agent as a systemd service (F1/F3 deliverable; this story
   seeds only the firewall self-check it calls before every claim, FR104).
6. Point the worker at the platform's Vault Transit instance for the client
   key and the cosign signing public key (FR101, FR111) — never the local
   file key, which refuses to start in production configuration (EC45).

## 4. What this story does NOT install

The full worker agent (claim loop, stage-in/out, air-gapped `docker run`) is
F1 (AXI-2966) and F3 (AXI-2977). This guide and its scripts cover the host
preparation (firewall, runtimes, registry/queue reachability) those stories'
systemd unit will run inside.
