.PHONY: bootstrap init plan apply destroy fmt validate tf-test output ssh \
        power-status power-up power-down data-status data-down data-up \
        down up status turn-on

ENV ?= dev

# Initialize Terraform with the env-specific backend
init:
	terraform init -backend-config=environments/$(ENV)/backend.hcl -reconfigure

# One-time per-env bootstrap: creates state bucket + lock table.
# Run this with local state before `make init` for that environment.
bootstrap:
	cd bootstrap && terraform init && terraform apply -var=environment=$(ENV)

plan:
	terraform plan \
	    -var-file=environments/$(ENV)/terraform.tfvars \
	    -var-file=environments/$(ENV)/images.tfvars

apply:
	terraform apply \
	    -var-file=environments/$(ENV)/terraform.tfvars \
	    -var-file=environments/$(ENV)/images.tfvars

destroy:
	terraform destroy \
	    -var-file=environments/$(ENV)/terraform.tfvars \
	    -var-file=environments/$(ENV)/images.tfvars

output:
	terraform output

# Convenience: SSH into the Lightsail instance via AWS CLI
ssh:
	@aws lightsail get-instance-access-details \
	    --instance-name "$$(terraform output -raw lightsail_instance_name)" \
	    --region "$$(terraform output -raw aws_region 2>/dev/null || echo eu-west-3)" \
	    --query 'accessDetails.[ipAddress,username]' --output text

fmt:
	terraform fmt -recursive

validate:
	terraform validate

# AXI-1301: offline `terraform test` (mock providers, plan only — never applies)
# for the tenant module and the root tenant wiring. Needs Terraform >= 1.9.
tf-test:
# Test files live in tftests/ (not the default tests/) so the 1.7-pinned
# terraform-cd `init` never parses them.
	cd modules/tenant && terraform init -backend=false -input=false -test-directory=tftests >/dev/null && terraform test -test-directory=tftests
	terraform init -backend=false -input=false -test-directory=tftests >/dev/null && terraform test -test-directory=tftests

# --- Cost power controls (ENV=production required for prod) --------------------
# Compute on/off (safe, daily). Never touches storage. See docs/power-runbook.md.
power-status:
	@scripts/power.sh $(ENV) status
power-up:
	@scripts/power.sh $(ENV) up
power-down:
	@scripts/power.sh $(ENV) down

# Data-tier park (long idle only; destructive for ElastiCache). Gate terraform-cd
# for the whole down->up window. See docs/power-runbook.md.
data-status:
	@scripts/power-data.sh $(ENV) status
data-down:
	@scripts/power-data.sh $(ENV) down
data-up:
	@scripts/power-data.sh $(ENV) up

# --- Whole deployment (compute + data tier) in one call -----------------------
# down: stop the app first, then park the data tier (RDS stop + Redis snapshot/delete).
# up:   bring the data tier back first, then start the app on a warm DB/Redis.
# ‼ `down`/`up` touch the data tier — gate terraform-cd for the whole window.
down:
	@scripts/power.sh $(ENV) down
	@scripts/power-data.sh $(ENV) down
up:
	@scripts/power-data.sh $(ENV) up
	@scripts/power.sh $(ENV) up
status:
	@scripts/power.sh $(ENV) status
	@scripts/power-data.sh $(ENV) status

# --- Validated one-call TURN-ON (preflight + safety gate + report) ------------
# Safer superset of `up`: read-only preflight that ABORTS if the Redis snapshot /
# state file is missing, an explicit YES gate, then data-up -> power-up, a
# consolidated turn-on report, and the post-verify (terraform plan) reminder.
# Preflight / dry-run:  make turn-on ENV=production
# Execute:              make turn-on ENV=production YES=1
turn-on:
	@scripts/power-up-all.sh $(ENV) $(if $(YES),--yes,)
