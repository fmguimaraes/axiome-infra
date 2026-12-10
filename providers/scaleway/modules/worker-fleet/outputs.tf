output "security_group_id" {
  value = scaleway_instance_security_group.worker.id
}

output "max_capacity" {
  description = "Keyed like var.pools — wired into the `scaleway` Fleet adapter's `max_capacity`."
  value       = { for k, p in var.pools : k => p.max_size }
}

output "commercial_types" {
  description = "Keyed like var.pools — wired into the `scaleway` Fleet adapter's `commercial_types`."
  value       = { for k, p in var.pools : k => p.commercial_type }
}

output "cloud_init_scripts" {
  description = "Keyed like var.pools — wired into the `scaleway` Fleet adapter's `cloud_init_scripts`."
  value       = local.cloud_init_scripts
  sensitive   = true
}
