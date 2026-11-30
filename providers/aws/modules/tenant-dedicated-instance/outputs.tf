output "instance_id" {
  description = "RDS instance identifier (for alarms/event subscriptions, mirroring modules/database-rds)."
  value       = aws_db_instance.this.identifier
}

output "endpoint" {
  value = aws_db_instance.this.address
}

output "port" {
  value = aws_db_instance.this.port
}

output "db_name" {
  description = "The instance's default database — admin-connection target only. The tenant's real database is created on top by modules/tenant."
  value       = aws_db_instance.this.db_name
}

output "username" {
  description = "RDS master (admin-only) username. Never a runtime credential."
  value       = aws_db_instance.this.username
}

output "password" {
  value     = random_password.admin.result
  sensitive = true
}
