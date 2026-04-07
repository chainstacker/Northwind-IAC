# Northwind AWS infrastructure (Terragrunt)

This repository defines **Northwind** production infrastructure on AWS using **Terragrunt** and **Terraform** modules. It includes networking, a public ALB, ECS Fargate services (**payment-api**, **user-api**), **RDS PostgreSQL**, **ECR**, security groups, and optional **GitHub OIDC** IAM resources.

## Architecture (high level)

- **VPC** — Private subnets for workloads, public subnets for the ALB, NAT for outbound access from private subnets ([terraform-aws-modules/vpc/aws](https://registry.terraform.io/modules/terraform-aws-modules/vpc/aws/latest)).
- **ALB** — Internet-facing HTTP/HTTPS with host-based routing to **payment-api** and **user-api** (`payment-api.northwind.com`, `user-api.northwind.com`).
- **ECS** — Fargate cluster and two services on **container port 80**, registered to ALB target groups.
- **RDS** — PostgreSQL **`db.t3.micro`** in **private subnets**; master credentials in **AWS Secrets Manager** (`manage_master_user_password`).
- **Security groups** — ALB (ingress 80/443 from the internet), ECS (ingress 80 from ALB), RDS (ingress **5432** from ECS only).
- **ECR** — `northwind-prod-image-repository` for application images.

State is stored in **S3** (see `root.hcl`). The backend bucket region is configured in `root.hcl`; stack resources for this project target **`us-east-1`** via `aws/us-east-1/region.hcl`.

## Prerequisites

- [Terraform](https://www.terraform.io/) (version pinned in CI workflows, e.g. ~1.9.x).
- [Terragrunt](https://terragrunt.gruntwork.io/) (version pinned in CI workflows, e.g. ~0.69.x).
- AWS credentials with rights to manage the resources above and to read/write the S3 backend.
- An **S3 bucket** (and usually **DynamoDB** for locking, if you add it) matching `root.hcl` remote state settings.

## Repository layout

| Path | Purpose |
|------|---------|
| `root.hcl` | Remote state, generated `provider.tf` / `backend.tf` |
| `modules/` | Shared Terragrunt `terraform { source = ... }` wrappers for public modules |
| `aws/us-east-1/prod/northwind/global/vpc/` | VPC |
| `aws/us-east-1/prod/northwind/global/iam/` | GitHub OIDC provider / role (if used) |
| `aws/us-east-1/prod/northwind/apps/security_groups/` | ALB, ECS, RDS security groups |
| `aws/us-east-1/prod/northwind/apps/alb/` | Application load balancer |
| `aws/us-east-1/prod/northwind/apps/ecr/` | ECR repository |
| `aws/us-east-1/prod/northwind/apps/ecs_cluster/` | ECS cluster |
| `aws/us-east-1/prod/northwind/apps/ecs_services/payment-api/` | Payment API service |
| `aws/us-east-1/prod/northwind/apps/ecs_services/user-api/` | User API service |
| `aws/us-east-1/prod/northwind/apps/rds/` | RDS PostgreSQL instance |
| `.github/workflows/` | CI for Terragrunt and ECS image deploys |

Hierarchy files such as `account.hcl`, `region.hcl`, `environment.hcl`, and `project.hcl` live under `aws/` and are merged into each stack via `read_terragrunt_config(find_in_parent_folders(...))`.

## Terragrunt usage

### Run all units under Northwind

From the repository root:

```bash
cd aws/us-east-1/prod/northwind
terragrunt run-all plan --terragrunt-non-interactive
terragrunt run-all apply --terragrunt-non-interactive -auto-approve
```

This matches the **working directory** used in GitHub Actions (`terraform-plan.yml` / `terraform-apply.yml`).

### Run a single module

```bash
cd aws/us-east-1/prod/northwind/apps/rds
terragrunt plan
terragrunt apply
```

### Suggested apply order (conceptual)

Terragrunt resolves **dependencies** when configured; in practice you want:

1. VPC  
2. Security groups (ALB → ECS → RDS, respecting their internal dependencies)  
3. ALB, ECR, ECS cluster  
4. RDS  
5. ECS services (depend on cluster, ALB, VPC, RDS for DB wiring)

If a unit fails because an output is missing, apply the upstream stack first.

## ECS and RDS

- ECS task definitions pull **host, username, password, and dbname** from the **RDS-managed Secrets Manager secret** (`db_instance_master_user_secret_arn`), using ECS `secrets` `valueFrom` with JSON keys (`:host::`, `:username::`, etc.).
- Plain environment variables supply **ports** (`POSTGRES_PORT`, `PGPORT`) from Terraform outputs.
- Your **ECS task execution role** must allow **`secretsmanager:GetSecretValue`** (and **KMS decrypt** if applicable) for that secret ARN. If tasks fail at startup with secret errors, extend IAM in the `custom-ecs-service` module.

Both APIs are configured against the **same** RDS database name (`northwind` in `apps/rds/terragrunt.hcl`) unless you change Terraform and Postgres layout.

## GitHub Actions

| Workflow | Trigger | Behavior |
|----------|---------|----------|
| `terraform-plan.yml` | Pull requests to `main` | `terragrunt run-all plan` under `aws/us-east-1/prod/northwind` |
| `terraform-apply.yml` | Push to `main` | `terragrunt run-all apply -auto-approve` |
| `deployment-ecs-api.yml` | Push to `main` (paths under `services/…` / `libs/`) or `workflow_dispatch` | Matrix build/push to ECR and **ECS rolling deploy** for **payment-api** / **user-api** |

### Required GitHub configuration

- Repository secret **`AWS_ROLE_ARN`** — IAM role for **OIDC** (`sts:AssumeRoleWithWebIdentity`) with permissions for Terraform state (S3) and resource changes; the deploy workflow also needs **ECR** and **ECS** permissions.
- Workflows assume **`AWS_REGION=us-east-1`** for Northwind workloads (see workflow `env` blocks).

## Application images and deploy workflow

- **ECR repository**: `northwind-prod-image-repository` (see `apps/ecr/terragrunt.hcl`).
- **Dockerfiles** expected at `services/payment-api/Dockerfile` and `services/user-api/Dockerfile` (adjust paths in the workflow if your repo differs).
- Image tags include **`<service>-latest`** and **`<service>-<sha>-<timestamp>`**; ECS is updated with a **new task definition** pointing at **`<service>-latest`**.

## DNS and TLS

- ALB listener rules use hostnames **`payment-api.northwind.com`** and **`user-api.northwind.com`**. Point **Route 53** (or your DNS) **A/AAAA alias** records at the ALB.
- For HTTPS, attach an **ACM certificate** in the same region as the ALB that covers those names (update `apps/alb/terragrunt.hcl` `certificate_arn`).

## Custom modules

This repo references **`${get_repo_root()}/modules/custom-ecs-service.hcl`** (and similar) for ECS. Ensure that module exists in your workspace or adjust `include` paths so Terragrunt can resolve it.

## Region and state notes

- **`root.hcl`** sets the **generated AWS provider** and **S3 backend** region (currently **`us-east-2`**).  
- **Northwind** resource configuration uses **`us-east-1`** in `aws/us-east-1/region.hcl`.  
If you see region mismatches, align `root.hcl` / provider generation with where you want Terraform to run and where the state bucket lives.

## License / ownership

Internal infrastructure as code for the Northwind project; adjust this section for your organization’s policy.
