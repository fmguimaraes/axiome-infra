output "launch_template_ids" {
  description = "Keyed like var.pools — wired into the `aws` Fleet adapter's `launch_template_ids`."
  value       = { for k, lt in aws_launch_template.worker : k => lt.id }
}

output "max_capacity" {
  description = "Keyed like var.pools — wired into the `aws` Fleet adapter's `max_capacity`."
  value       = { for k, p in var.pools : k => p.max_size }
}

output "autoscaling_group_names" {
  value = { for k, asg in aws_autoscaling_group.worker : k => asg.name }
}

output "security_group_id" {
  value = aws_security_group.worker.id
}

output "subnet_ids" {
  value = [for s in aws_subnet.worker : s.id]
}

output "route_table_id" {
  description = "The per-target acceptance check (NFR20, AC44) asserts this route table carries no 0.0.0.0/0 route."
  value       = aws_route_table.worker.id
}
