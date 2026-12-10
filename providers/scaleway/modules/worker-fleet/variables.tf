# AXI-2979 (FR117, FR118, FR119) — Scaleway worker fleet: Private Network
# only (no public IP, no route to the internet), egress limited to the
# FR42 destinations, metadata unreachable from containers. There is no
# Scaleway equivalent of an AWS launch template; the `scaleway` Fleet
# adapter (axiome-bio-compute `src/fleet/scaleway.py`) creates each host
# directly through the Instances API, using this module's security group
# and Private Network id, and pushes the SAME cloud-init script this
# module renders (NFR22) as that server's `user_data/cloud-init`.

variable "naming_prefix" {
  type = string
}

variable "environment" {
  type = string
}

variable "scaleway_project_id" {
  type = string
}

variable "scaleway_zone" {
  type    = string
  default = "fr-par-1"
}

variable "private_network_id" {
  description = "The Scaleway Private Network the worker hosts attach to (no public IP, FR118)."
  type        = string
}

variable "egress_destinations" {
  description = "FR42 destinations — mirrors the AWS module's variable of the same name."
  type = list(object({
    name = string
    cidr = string
    port = number
  }))
}

variable "pools" {
  description = "One (pool, host_class) entry per map key, mirroring the AWS module's `pools`."
  type = map(object({
    pool            = string
    host_class      = string
    commercial_type = string
    max_size        = number
  }))
}

variable "worker_image_ref" {
  type = string
}

variable "image_id" {
  description = "Scaleway image id (base OS the cloud-init script runs on top of)."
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
  type = string
}

variable "tags" {
  type    = list(string)
  default = []
}
