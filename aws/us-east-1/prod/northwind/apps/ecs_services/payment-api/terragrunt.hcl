include {
  path = find_in_parent_folders("root.hcl")
}

include "ecs_service" {
  path = "${get_repo_root()}/modules/custom-ecs-service.hcl"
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
}

dependency "vpc" {
  config_path = "../../vpc"
  mock_outputs_allowed_terraform_commands = ["init", "validate", "plan"]
  mock_outputs = {
    vpc_id = "vpc-04e3e1e302f8c8f06"
    private_subnets = [
      "subnet-003601fe683fd1111",
      "subnet-0f0787cffc6ae1112",
      "subnet-00e05034aa90b1112"
    ]
  }
  mock_outputs_merge_strategy_with_state = "shallow"
}

dependency "ecs_cluster" {
  config_path = "../../ecs_cluster"
  mock_outputs_allowed_terraform_commands = ["init", "validate", "plan"]
  mock_outputs = {
    cluster_id = "arn:aws:ecs:us-east-1:123456789012:cluster/Northwind-production-ecs-cluster"
  }
  mock_outputs_merge_strategy_with_state = "shallow"
}

dependency "sg_ecs" {
  config_path = "../../security_groups/ecs_services"
  mock_outputs_allowed_terraform_commands = ["init", "validate", "plan"]
  mock_outputs = {
    security_group_id = "sg-02092eea015a2eade"
  }
  mock_outputs_merge_strategy_with_state = "shallow"
}

dependency "sg_alb" {
  config_path = "../../security_groups/alb"
  mock_outputs_allowed_terraform_commands = ["init", "validate", "plan"]
  mock_outputs = {
    security_group_id = "sg-02092eea015a2eade"
  }
  mock_outputs_merge_strategy_with_state = "shallow"
}

dependency "alb" {
  config_path = "../../alb"
  mock_outputs_allowed_terraform_commands = ["init", "validate", "plan"]
  mock_outputs = {
    target_group_arns = [
      "arn:aws:elasticloadbalancing:us-east-1:123456789012:targetgroup/northwind-payment-api-production/aaaaaaaaaaaaaaaa",
      "arn:aws:elasticloadbalancing:us-east-1:123456789012:targetgroup/northwind-user-api-production/bbbbbbbbbbbbbbbb",
    ]
  }
  mock_outputs_merge_strategy_with_state = "shallow"
}

dependency "rds" {
  config_path = "../../rds"
  mock_outputs_allowed_terraform_commands = ["init", "validate", "plan"]
  mock_outputs = {
    db_instance_address                = "northwind-production-postgres.mock.us-east-1.rds.amazonaws.com"
    db_instance_endpoint               = "northwind-production-postgres.mock.us-east-1.rds.amazonaws.com:5432"
    db_instance_name                   = "northwind"
    db_instance_port                   = 5432
    db_instance_master_user_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:rds!db-mock-mock-mock-mock-mockAbCdEf"
  }
  mock_outputs_merge_strategy_with_state = "shallow"
}

inputs = {
  name        = "payment-api"
  cluster_arn = dependency.ecs_cluster.outputs.cluster_id
  vpc_id      = dependency.vpc.outputs.vpc_id

  cpu    = 512
  memory = 1024

  container_definitions = {
    payment-api = {
      cpu       = 512
      memory    = 1024
      essential = true
      # Replace with your ECR image when ready; nginx listens on 80 by default (good for ALB smoke tests)
      image = "public.ecr.aws/docker/library/nginx:alpine"

      port_mappings = [
        {
          name          = "payment-api-80-tcp"
          containerPort = 80
          hostPort      = 80
          protocol      = "tcp"
          appProtocol   = "http"
        }
      ]

      secrets = [
        {
          name      = "POSTGRES_HOST"
          valueFrom = "${dependency.rds.outputs.db_instance_master_user_secret_arn}:host::"
        },
        {
          name      = "POSTGRES_USER"
          valueFrom = "${dependency.rds.outputs.db_instance_master_user_secret_arn}:username::"
        },
        {
          name      = "POSTGRES_PASSWORD"
          valueFrom = "${dependency.rds.outputs.db_instance_master_user_secret_arn}:password::"
        },
        {
          name      = "PGHOST"
          valueFrom = "${dependency.rds.outputs.db_instance_master_user_secret_arn}:host::"
        },
        {
          name      = "PGUSER"
          valueFrom = "${dependency.rds.outputs.db_instance_master_user_secret_arn}:username::"
        },
        {
          name      = "PGPASSWORD"
          valueFrom = "${dependency.rds.outputs.db_instance_master_user_secret_arn}:password::"
        },
        {
          name      = "POSTGRES_DB"
          valueFrom = "${dependency.rds.outputs.db_instance_master_user_secret_arn}:dbname::"
        },
        {
          name      = "PGDATABASE"
          valueFrom = "${dependency.rds.outputs.db_instance_master_user_secret_arn}:dbname::"
        },
      ]

      environment = [
        { name = "ENV", value = "production" },
        { name = "SERVICE_NAME", value = "payment-api" },
        { name = "PORT", value = "80" },
        { name = "LOG_LEVEL", value = "info" },
        { name = "PUBLIC_BASE_URL", value = "https://payment-api.northwind.com" },
        { name = "USER_API_BASE_URL", value = "https://user-api.northwind.com" },
        { name = "POSTGRES_PORT", value = "${dependency.rds.outputs.db_instance_port}" },
        { name = "PGPORT", value = "${dependency.rds.outputs.db_instance_port}" },
        { name = "REDIS_URL", value = "redis://northwind-cache.example.cache.amazonaws.com:6379/0" },
      ]

      log_configuration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = "/ecs/northwind-payment-api"
          "awslogs-region"        = "us-east-1"
          "awslogs-stream-prefix" = "ecs"
          "awslogs-create-group"  = "true"
          "mode"                  = "non-blocking"
          "max-buffer-size"       = "25m"
        }
      }
    }
  }

  # service_connect_configuration = {
  #   namespace = "northwind.local"
  #   service = {
  #     client_alias = {
  #       port     = 80
  #       dns_name = "payment-api"
  #     }
  #     port_name      = "payment-api-80-tcp"
  #     discovery_name = "payment-api"
  #   }
  # }

  load_balancer = {
    service = {
      target_group_arn = dependency.alb.outputs.target_group_arns[0]
      container_name   = "payment-api"
      container_port   = 80
    }
  }

  subnet_ids = dependency.vpc.outputs.private_subnets
  security_group_rules = {
    alb_ingress_80 = {
      type                     = "ingress"
      from_port                = 80
      to_port                  = 80
      protocol                 = "tcp"
      description              = "HTTP from public ALB"
      source_security_group_id = dependency.sg_alb.outputs.security_group_id
    }
    egress_all = {
      type        = "egress"
      from_port   = 0
      to_port     = 65535
      protocol    = "tcp"
      cidr_blocks = ["0.0.0.0/0"]
    }
  }

  tags = {
    Terraform   = "true"
    Environment = "${local.locals.environment_name}"
    Project     = "${local.locals.project_name}"
    ProjectCode = "${local.locals.project_code}"
    Service     = "payment-api"
    Domain      = "payment-api.northwind.com"
  }
}
