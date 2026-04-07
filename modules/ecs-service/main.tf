resource "aws_ecs_service" "this" {
  name            = var.name
  cluster         = var.cluster_arn
  task_definition = aws_ecs_task_definition.this.arn
  desired_count   = var.desired_count
  launch_type     = var.launch_type

  network_configuration {
    subnets          = var.subnet_ids
    security_groups  = [aws_security_group.this.id]
    assign_public_ip = var.assign_public_ip
  }

  dynamic "load_balancer" {
    for_each = var.load_balancer != null ? var.load_balancer : {}
    content {
      target_group_arn = load_balancer.value.target_group_arn
      container_name   = load_balancer.value.container_name
      container_port   = load_balancer.value.container_port
    }
  }

  dynamic "service_connect_configuration" {
    for_each = var.service_connect_configuration != null ? [var.service_connect_configuration] : []
    content {
      enabled   = true
      namespace = service_connect_configuration.value.namespace
      
      dynamic "service" {
        for_each = service_connect_configuration.value.service != null ? [service_connect_configuration.value.service] : []
        content {
          port_name      = service.value.port_name
          discovery_name = service.value.discovery_name
          
          dynamic "client_alias" {
            for_each = service.value.client_alias != null ? [service.value.client_alias] : []
            content {
              port     = client_alias.value.port
              dns_name = client_alias.value.dns_name
            }
          }
        }
      }
    }
  }

  tags = var.tags
}

resource "aws_ecs_task_definition" "this" {
  family                   = var.name
  network_mode             = "awsvpc"
  requires_compatibilities = [var.launch_type]
  cpu                      = var.cpu
  memory                   = var.memory
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn           = aws_iam_role.task.arn

  container_definitions = jsonencode([
    for name, config in var.container_definitions : {
      name      = name
      image     = config.image
      cpu       = config.cpu
      memory    = config.memory
      essential = config.essential

      portMappings = [
        for port in config.port_mappings : {
          name          = port.name
          containerPort = port.containerPort
          hostPort      = port.hostPort
          protocol      = port.protocol
          appProtocol   = port.appProtocol
        }
      ]

      environment = config.environment

      secrets = try(config.secrets, [])

      healthCheck = try(config.health_check, null) != null ? {
        command     = config.health_check.command
        interval    = config.health_check.interval
        timeout     = config.health_check.timeout
        retries     = config.health_check.retries
        startPeriod = config.health_check.start_period
      } : null

      logConfiguration = {
        logDriver = config.log_configuration.logDriver
        options   = config.log_configuration.options
      }
    }
  ])

  tags = var.tags
}

resource "aws_security_group" "this" {
  name_prefix = "${var.name}-"
  vpc_id      = var.vpc_id

  dynamic "ingress" {
    for_each = {
      for k, v in var.security_group_rules : k => v
      if v.type == "ingress"
    }
    content {
      from_port       = ingress.value.from_port
      to_port         = ingress.value.to_port
      protocol        = ingress.value.protocol
      cidr_blocks     = try(ingress.value.cidr_blocks, null)
      security_groups = try(ingress.value.source_security_group_id, null) != null ? [ingress.value.source_security_group_id] : null
      description     = try(ingress.value.description, null)
    }
  }

  dynamic "egress" {
    for_each = {
      for k, v in var.security_group_rules : k => v
      if v.type == "egress"
    }
    content {
      from_port   = egress.value.from_port
      to_port     = egress.value.to_port
      protocol    = egress.value.protocol
      cidr_blocks = try(egress.value.cidr_blocks, null)
      description = try(egress.value.description, null)
    }
  }

  tags = var.tags
}

# IAM roles for ECS task execution and task
resource "aws_iam_role" "execution" {
  name_prefix = "${var.name}-execution-"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "ecs-tasks.amazonaws.com"
        }
      }
    ]
  })

  tags = var.tags
}

resource "aws_iam_role_policy_attachment" "execution" {
  role       = aws_iam_role.execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

# Additional policy for accessing SSM Parameter Store secrets
resource "aws_iam_role_policy" "execution_ssm" {
  name_prefix = "${var.name}-execution-ssm-"
  role        = aws_iam_role.execution.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "ssm:GetParameters",
          "ssm:GetParameter",
          "ssm:GetParametersByPath"
        ]
        Resource = [
          "arn:aws:ssm:*:*:parameter/mainnet/*",
          "arn:aws:ssm:*:*:parameter/hundred/*"
        ]
      }
    ]
  })
}

# Additional policy for accessing AWS Secrets Manager
resource "aws_iam_role_policy" "execution_secrets_manager" {
  name_prefix = "${var.name}-execution-secrets-"
  role        = aws_iam_role.execution.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "secretsmanager:GetSecretValue",
          "secretsmanager:DescribeSecret"
        ]
        Resource = [
          "arn:aws:secretsmanager:*:*:secret:HUNDRED_DEX_*",
          "arn:aws:secretsmanager:*:*:secret:HUNDRED_DEV_DEX_*"
        ]
      },
      {
        Effect = "Allow"
        Action = [
          "kms:Decrypt",
          "kms:DescribeKey"
        ]
        Resource = "*"
        Condition = {
          StringEquals = {
            "kms:ViaService" = [
              "secretsmanager.us-east-1.amazonaws.com"
            ]
          }
        }
      }
    ]
  })
}

# Additional policy for CloudWatch Logs
resource "aws_iam_role_policy" "execution_logs" {
  name_prefix = "${var.name}-execution-logs-"
  role        = aws_iam_role.execution.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents",
          "logs:DescribeLogGroups",
          "logs:DescribeLogStreams"
        ]
        Resource = [
          "arn:aws:logs:*:*:log-group:/ecs/*",
          "arn:aws:logs:*:*:log-group:/ecs/*:*"
        ]
      }
    ]
  })
}

resource "aws_iam_role" "task" {
  name_prefix = "${var.name}-task-"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "ecs-tasks.amazonaws.com"
        }
      }
    ]
  })

  tags = var.tags
}