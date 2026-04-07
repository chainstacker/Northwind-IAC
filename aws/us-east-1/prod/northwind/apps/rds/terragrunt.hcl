include {
  path = find_in_parent_folders("root.hcl")
}

include "rds" {
  path = "${get_repo_root()}/modules/terraform-aws-modules_rds.hcl"
}

locals {
  account_locals = read_terragrunt_config(find_in_parent_folders("account.hcl")).locals
  region_locals  = read_terragrunt_config(find_in_parent_folders("region.hcl")).locals
  env_locals     = read_terragrunt_config(find_in_parent_folders("environment.hcl")).locals
  project_locals = read_terragrunt_config(find_in_parent_folders("project.hcl")).locals
  module_locals  = try(read_terragrunt_config("module.hcl").locals, {})
  locals = merge(
    local.account_locals,
    local.region_locals,
    local.project_locals,
    local.env_locals,
    local.module_locals
  )

  db_identifier = "${lower(replace(local.locals.project_name, " ", "-"))}-${local.locals.environment_name}-postgres"
}

dependency "vpc" {
  config_path = "../../global/vpc"
  mock_outputs_allowed_terraform_commands = ["init", "validate", "plan"]
  mock_outputs = {
    vpc_id = "vpc-04e3e1e302f8c8f06"
    private_subnets = [
      "subnet-003601fe683fd1111",
      "subnet-0f0787cffc6ae1112",
    ]
  }
  mock_outputs_merge_strategy_with_state = "shallow"
}

dependency "sg_rds" {
  config_path = "../security_groups/rds"
  mock_outputs_allowed_terraform_commands = ["init", "validate", "plan"]
  mock_outputs = {
    security_group_id = "sg-rds-mock00000000"
  }
  mock_outputs_merge_strategy_with_state = "shallow"
}

inputs = {
  identifier = local.db_identifier

  engine               = "postgres"
  engine_version       = "16.4"
  family               = "postgres16"
  major_engine_version = "16"
  instance_class       = "db.t3.micro"

  allocated_storage     = 20
  max_allocated_storage = 50
  storage_type          = "gp3"
  storage_encrypted     = true

  db_name  = "northwind"
  username = "northwind_admin"
  port     = "5432"

  manage_master_user_password = true

  create_db_subnet_group = true
  subnet_ids             = dependency.vpc.outputs.private_subnets
  publicly_accessible    = false

  vpc_security_group_ids = [dependency.sg_rds.outputs.security_group_id]

  multi_az            = false
  deletion_protection = true
  skip_final_snapshot = false

  backup_retention_period = 7
  maintenance_window      = "mon:04:00-mon:05:00"
  backup_window           = "03:00-04:00"

  tags = {
    Terraform   = "true"
    Environment = "${local.locals.environment_name}"
    Project     = "${local.locals.project_name}"
    ProjectCode = "${local.locals.project_code}"
    Name        = local.db_identifier
  }
}
