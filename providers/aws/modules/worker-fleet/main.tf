# AXI-2979 (Area L) — FR116, FR118, FR119.

data "aws_region" "current" {}

# ---------------- Network: isolated subnets, no internet route (FR118) ----

resource "aws_subnet" "worker" {
  for_each = { for idx, s in var.isolated_subnets : idx => s }

  vpc_id                  = var.vpc_id
  cidr_block              = each.value.cidr_block
  availability_zone       = each.value.availability_zone
  map_public_ip_on_launch = false
  tags                    = merge(var.tags, { Name = "${var.naming_prefix}-worker-${each.key}" })
}

# Local route only (implicit) — deliberately NO aws_route to an internet
# gateway or a NAT gateway. The acceptance check (NFR20, AC44) asserts this
# route table carries no 0.0.0.0/0 route.
resource "aws_route_table" "worker" {
  vpc_id = var.vpc_id
  tags   = merge(var.tags, { Name = "${var.naming_prefix}-worker-isolated" })
}

resource "aws_route_table_association" "worker" {
  for_each       = aws_subnet.worker
  subnet_id      = each.value.id
  route_table_id = aws_route_table.worker.id
}

# S3 gateway endpoint: the registry and object storage are reachable from
# the isolated subnet WITHOUT any internet route (FR42/FR118).
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = var.vpc_id
  service_name      = "com.amazonaws.${data.aws_region.current.name}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.worker.id]
  tags              = merge(var.tags, { Name = "${var.naming_prefix}-worker-s3-endpoint" })
}

# ---------------- Security group: egress limited to FR42 destinations -----

resource "aws_security_group" "worker" {
  name        = "${var.naming_prefix}-worker-fleet"
  description = "Worker hosts: no inbound, egress limited to FR42 destinations"
  vpc_id      = var.vpc_id
  tags        = merge(var.tags, { Name = "${var.naming_prefix}-worker-fleet" })
}

resource "aws_vpc_security_group_egress_rule" "fr42" {
  for_each = { for d in var.egress_destinations : d.name => d }

  security_group_id = aws_security_group.worker.id
  description       = each.value.name
  cidr_ipv4         = each.value.cidr
  from_port         = each.value.port
  to_port           = each.value.port
  ip_protocol       = "tcp"
}

# No aws_vpc_security_group_ingress_rule at all — no inbound connection is
# accepted (NFR3). No catch-all egress rule either (FR118).

# ---------------- IAM: minimal instance profile, no S3/ECR wildcard --------

resource "aws_iam_role" "worker" {
  name = "${var.naming_prefix}-worker-fleet"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
  tags = var.tags
}

resource "aws_iam_instance_profile" "worker" {
  name = "${var.naming_prefix}-worker-fleet"
  role = aws_iam_role.worker.name
}

# ---------------- Launch template + ASG per (pool, host class) -------------

locals {
  # worker-init.sh.tftpl MUST stay byte-identical with its Scaleway twin
  # (NFR22) — only these template variables differ per target.
  nftables_allowlist_script = file("${path.module}/../../../../scripts/external-exec/nftables-allowlist.sh")
  egress_dest_args          = join(" ", [for d in var.egress_destinations : "${d.cidr}:${d.port}"])

  user_data_by_key = {
    for key, p in var.pools : key => base64encode(templatefile("${path.module}/../../cloud-init/worker-init.sh.tftpl", {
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
    }))
  }
}

resource "aws_launch_template" "worker" {
  for_each = var.pools

  name_prefix   = "${var.naming_prefix}-worker-${each.key}-"
  image_id      = each.value.ami_id
  instance_type = each.value.instance_type

  iam_instance_profile {
    arn = aws_iam_instance_profile.worker.arn
  }

  network_interfaces {
    associate_public_ip_address = false
    subnet_id                   = values(aws_subnet.worker)[0].id
    security_groups             = [aws_security_group.worker.id]
  }

  # IMDSv2 required, hop limit 1 (FR118). No client container ever needs
  # metadata (it runs with `--network none`, FR49); the worker process
  # itself is the only consumer, at hop 0.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  user_data = local.user_data_by_key[each.key]

  tag_specifications {
    resource_type = "instance"
    tags = merge(var.tags, {
      Name                = "${var.naming_prefix}-worker-${each.key}"
      "axiome:managed-by" = "axiome-fleet"
      "axiome:pool"       = each.value.pool
      "axiome:host-class" = each.value.host_class
    })
  }

  tags = var.tags
}

# One ASG per (pool, host class) — FR116's "one group per ... from a launch
# template". min/desired = 0: the `aws` Fleet adapter grows/shrinks the pool
# with direct `RunInstances`/`TerminateInstances` calls (its port contract
# needs the created host's id synchronously); `max_size` is this pair's
# capacity ceiling and the input to a future scaling policy.
resource "aws_autoscaling_group" "worker" {
  for_each = var.pools

  name                = "${var.naming_prefix}-worker-${each.key}"
  vpc_zone_identifier = [for s in aws_subnet.worker : s.id]
  min_size            = 0
  max_size            = each.value.max_size
  desired_capacity    = 0

  launch_template {
    id      = aws_launch_template.worker[each.key].id
    version = "$Latest"
  }

  tag {
    key                 = "axiome:pool"
    value               = each.value.pool
    propagate_at_launch = true
  }
}
