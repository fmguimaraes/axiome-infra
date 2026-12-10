# AXI-2979 (Area L) — FR117, FR118, FR119.

# Default-deny both ways; egress opened only to the FR42 destinations
# (mirrors the AWS module's security group). No inbound rule at all (NFR3).
resource "scaleway_instance_security_group" "worker" {
  name                    = "${var.naming_prefix}-worker-fleet"
  description             = "Worker hosts: no inbound, egress limited to FR42 destinations"
  inbound_default_policy  = "drop"
  outbound_default_policy = "drop"

  dynamic "outbound_rule" {
    for_each = var.egress_destinations
    content {
      action   = "accept"
      protocol = "TCP"
      port     = outbound_rule.value.port
      ip_range = outbound_rule.value.cidr
    }
  }
}

locals {
  # worker-init.sh.tftpl MUST stay byte-identical with its AWS twin (NFR22)
  # — only these template variables differ per target.
  nftables_allowlist_script = file("${path.module}/../../../../scripts/external-exec/nftables-allowlist.sh")
  egress_dest_args          = join(" ", [for d in var.egress_destinations : "${d.cidr}:${d.port}"])

  # Rendered per (pool, host class); the `scaleway` Fleet adapter pushes the
  # matching entry as the created server's user_data/cloud-init (there is no
  # Scaleway "launch template" resource to attach it to ahead of time).
  cloud_init_scripts = {
    for key, p in var.pools : key => templatefile("${path.module}/../../cloud-init/worker-init.sh.tftpl", {
      nftables_allowlist_script = local.nftables_allowlist_script
      egress_destinations       = local.egress_dest_args
      bio_compute_base_url      = var.bio_compute_base_url
      worker_id                 = var.worker_id
      worker_secret             = var.worker_secret
      worker_amqp_url           = var.worker_amqp_url
      worker_pool               = p.pool
      worker_host_classes       = p.host_class
      worker_env                = var.worker_env
      cosign_public_key_pem     = var.cosign_public_key_pem
      registry_pull_token       = var.registry_pull_token
      registry_pull_username    = var.registry_pull_username
      registry_endpoint         = var.registry_endpoint
      worker_image_ref          = var.worker_image_ref
    })
  }
}
