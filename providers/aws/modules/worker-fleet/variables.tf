# AXI-2979 (FR116, FR118, FR119) — AWS worker fleet: isolated subnets with no
# internet route, a launch template + auto-scaling group per (pool, host
# class), IMDSv2-only with a hop limit of 1. The `aws` Fleet adapter
# (axiome-bio-compute `src/fleet/aws.py`) creates/destroys instances from the
# launch template this module outputs; it does not scale the ASG directly —
# see that module's docstring for why.

variable "naming_prefix" {
  description = "Naming prefix for resources"
  type        = string
}

variable "environment" {
  type = string
}

variable "vpc_id" {
  description = "VPC the worker fleet's isolated subnets attach to."
  type        = string
}

variable "isolated_subnets" {
  description = <<-EOT
    One entry per AZ: a dedicated subnet for worker hosts with NO route to
    the internet (FR118) — this module's own route table carries only the
    VPC-local route plus the S3 gateway endpoint, never a NAT gateway or an
    internet gateway.
  EOT
  type = list(object({
    cidr_block        = string
    availability_zone = string
  }))
}

variable "egress_destinations" {
  description = <<-EOT
    FR42 destinations the worker host may reach: RabbitMQ, bio-compute, the
    registry, the registry token service and the key provider. Each entry's
    `cidr` is the destination's VPC-internal CIDR (or /32 of a single host);
    `port` is its TCP port. Rendered into BOTH the security group's egress
    rules and the host-firewall allowlist (nftables-allowlist.sh) baked into
    every target the same way (NFR3).
  EOT
  type = list(object({
    name = string
    cidr = string
    port = number
  }))
}

variable "pools" {
  description = <<-EOT
    One launch template + auto-scaling group per map key (by convention
    "<pool>-<host_class>"). `max_size` is this (pool, host_class) pair's
    capacity ceiling — the `aws` Fleet adapter's `capacity()` sums it per
    pool.
  EOT
  type = map(object({
    pool          = string # "cpu" | "gpu" (src/fleet/port.py Pool)
    host_class    = string
    instance_type = string
    ami_id        = string
    max_size      = number
  }))
}

variable "worker_image_ref" {
  description = "The worker package image, pinned by digest (NFR22), e.g. `<registry>/worker@sha256:<digest>`."
  type        = string
}

variable "registry_endpoint" {
  type = string
}

variable "registry_pull_username" {
  type = string
}

variable "registry_pull_token" {
  type      = string
  sensitive = true
}

variable "bio_compute_base_url" {
  type = string
}

variable "worker_amqp_url" {
  type      = string
  sensitive = true
}

variable "worker_id" {
  type = string
}

variable "worker_secret" {
  type      = string
  sensitive = true
}

variable "worker_env" {
  type    = string
  default = "production"
}

variable "cosign_public_key_pem" {
  description = "PEM-encoded cosign public key the worker verifies client-image signatures against (FR101)."
  type        = string
}

variable "tags" {
  type    = map(string)
  default = {}
}
