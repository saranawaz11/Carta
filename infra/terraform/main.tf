provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      ManagedBy       = "carta-terraform"
      CartaDeployment = var.deployment_name
    }
  }
}

data "aws_caller_identity" "current" {}

data "aws_partition" "current" {}

data "aws_vpc" "selected" {
  id = var.vpc_id
}

data "aws_subnet" "selected" {
  id = var.subnet_id

  lifecycle {
    postcondition {
      condition     = self.vpc_id == var.vpc_id && self.state == "available"
      error_message = "subnet_id must be an available subnet of vpc_id."
    }
  }
}

data "aws_key_pair" "selected" {
  key_name = var.key_pair_name
}

data "aws_route_tables" "explicit" {
  vpc_id = var.vpc_id

  filter {
    name   = "association.subnet-id"
    values = [var.subnet_id]
  }
}

data "aws_route_tables" "main" {
  vpc_id = var.vpc_id

  filter {
    name   = "association.main"
    values = ["true"]
  }
}

data "aws_route_table" "effective" {
  for_each = toset(
    length(data.aws_route_tables.explicit.ids) > 0
    ? data.aws_route_tables.explicit.ids
    : data.aws_route_tables.main.ids
  )

  route_table_id = each.value
}

data "aws_ami" "amazon_linux_2023" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-kernel-*-x86_64"]
  }

  filter {
    name   = "architecture"
    values = ["x86_64"]
  }

  filter {
    name   = "state"
    values = ["available"]
  }
}

data "aws_kms_alias" "ssm" {
  name = "alias/aws/ssm"
}

locals {
  parameter_prefix      = "/carta/${var.deployment_name}/config"
  status_parameter_name = "/carta/${var.deployment_name}/status"
  name_prefix           = "carta-${var.deployment_name}"

  subnet_is_public = anytrue([
    for table in data.aws_route_table.effective : anytrue([
      for route in table.routes :
      route.cidr_block == "0.0.0.0/0" && try(startswith(route.gateway_id, "igw-"), false)
    ])
  ])

  plain_settings = {
    "frontend/NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY" = var.clerk_publishable_key
    "frontend/NEXT_PUBLIC_CLERK_SIGN_IN_URL"     = var.clerk_sign_in_url
    "frontend/NEXT_PUBLIC_CLERK_SIGN_UP_URL"     = var.clerk_sign_up_url
    "backend/CLERK_ISSUER"                       = var.clerk_issuer
    "backend/OPENAI_CHAT_MODEL"                  = var.openai_chat_model
    "backend/OPENAI_EMBEDDING_MODEL"             = var.openai_embedding_model
    "backend/OPENAI_TRANSCRIBE_MODEL"            = var.openai_transcribe_model
    "backend/VOICE_VAD_THRESHOLD"                = tostring(var.voice_vad_threshold)
    "backend/VOICE_SILENCE_MS"                   = tostring(var.voice_silence_ms)
  }

  bootstrap_args = join(" ", [
    "'${var.deployment_name}'",
    "'${local.parameter_prefix}'",
    "'${local.status_parameter_name}'",
    "'${var.github_repository}'",
    "'${var.git_ref}'",
    "'${var.aws_region}'",
  ])
}

resource "aws_security_group" "carta" {
  name        = "${local.name_prefix}-ingress"
  description = "Carta public HTTP/HTTPS and operator SSH"
  vpc_id      = var.vpc_id

  tags = {
    Name = "${local.name_prefix}-ingress"
  }
}

resource "aws_vpc_security_group_ingress_rule" "http" {
  security_group_id = aws_security_group.carta.id
  description       = "Public HTTP (redirects to HTTPS)"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_ingress_rule" "https" {
  security_group_id = aws_security_group.carta.id
  description       = "Public HTTPS"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_ingress_rule" "ssh" {
  security_group_id = aws_security_group.carta.id
  description       = "Operator SSH"
  ip_protocol       = "tcp"
  from_port         = 22
  to_port           = 22
  cidr_ipv4         = var.authorized_ssh_cidr
}

resource "aws_vpc_security_group_egress_rule" "all" {
  security_group_id = aws_security_group.carta.id
  description       = "Outbound access for packages, GitHub, Neon, Clerk, and OpenAI"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_ssm_parameter" "database_url" {
  name             = "${local.parameter_prefix}/backend/DATABASE_URL"
  type             = "SecureString"
  value_wo         = var.database_url
  value_wo_version = var.secret_version
}

resource "aws_ssm_parameter" "openai_api_key" {
  name             = "${local.parameter_prefix}/backend/OPENAI_API_KEY"
  type             = "SecureString"
  value_wo         = var.openai_api_key
  value_wo_version = var.secret_version
}

resource "aws_ssm_parameter" "clerk_secret_key" {
  name             = "${local.parameter_prefix}/frontend/CLERK_SECRET_KEY"
  type             = "SecureString"
  value_wo         = var.clerk_secret_key
  value_wo_version = var.secret_version
}

resource "aws_ssm_parameter" "plain" {
  for_each = local.plain_settings

  name  = "${local.parameter_prefix}/${each.key}"
  type  = "String"
  value = each.value
}

resource "aws_ssm_parameter" "status" {
  name  = local.status_parameter_name
  type  = "String"
  value = jsonencode({ state = "pending", stage = "not-started", detail = "", commit = "" })

  lifecycle {
    ignore_changes = [value]
  }
}

data "aws_iam_policy_document" "assume_ec2" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "instance" {
  statement {
    sid = "ReadDeploymentParameters"
    actions = [
      "ssm:GetParameter",
      "ssm:GetParameters",
      "ssm:GetParametersByPath",
    ]
    resources = [
      "arn:${data.aws_partition.current.partition}:ssm:${var.aws_region}:${data.aws_caller_identity.current.account_id}:parameter${local.parameter_prefix}",
      "arn:${data.aws_partition.current.partition}:ssm:${var.aws_region}:${data.aws_caller_identity.current.account_id}:parameter${local.parameter_prefix}/*",
    ]
  }

  statement {
    sid       = "WriteDeploymentStatus"
    actions   = ["ssm:PutParameter"]
    resources = [aws_ssm_parameter.status.arn]
  }

  statement {
    sid       = "DecryptViaSsm"
    actions   = ["kms:Decrypt"]
    resources = [data.aws_kms_alias.ssm.target_key_arn]

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["ssm.${var.aws_region}.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "instance" {
  name               = "${local.name_prefix}-${var.aws_region}"
  assume_role_policy = data.aws_iam_policy_document.assume_ec2.json
}

resource "aws_iam_role_policy" "instance" {
  name   = "deployment-parameters"
  role   = aws_iam_role.instance.id
  policy = data.aws_iam_policy_document.instance.json
}

resource "aws_iam_instance_profile" "instance" {
  name = "${local.name_prefix}-${var.aws_region}"
  role = aws_iam_role.instance.name
}

resource "aws_eip" "carta" {
  domain = "vpc"

  tags = {
    Name = "${local.name_prefix}-eip"
  }
}

resource "aws_instance" "carta" {
  ami                         = data.aws_ami.amazon_linux_2023.id
  instance_type               = var.instance_type
  key_name                    = data.aws_key_pair.selected.key_name
  subnet_id                   = var.subnet_id
  vpc_security_group_ids      = [aws_security_group.carta.id]
  iam_instance_profile        = aws_iam_instance_profile.instance.name
  associate_public_ip_address = false
  user_data_replace_on_change = true

  # The script header and bootstrap.sh hold no secrets; the instance reads
  # secrets from SSM through its role.
  user_data = <<-EOT
    #!/bin/bash
    set -euo pipefail
    exec > /var/log/carta-bootstrap.log 2>&1
    cat > /root/carta-bootstrap.sh <<'CARTA_BOOTSTRAP_EOF'
    ${indent(4, file("${path.module}/../bootstrap.sh"))}
    CARTA_BOOTSTRAP_EOF
    chmod 700 /root/carta-bootstrap.sh
    /root/carta-bootstrap.sh ${local.bootstrap_args}
  EOT

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
    instance_metadata_tags      = "disabled"
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_size_gb
    encrypted             = true
    delete_on_termination = true
  }

  tags = {
    Name = "${local.name_prefix}-instance"
  }

  depends_on = [
    aws_ssm_parameter.database_url,
    aws_ssm_parameter.openai_api_key,
    aws_ssm_parameter.clerk_secret_key,
    aws_ssm_parameter.plain,
    aws_iam_role_policy.instance,
  ]

  lifecycle {
    precondition {
      condition     = local.subnet_is_public
      error_message = "subnet_id is not public: its route table has no 0.0.0.0/0 route to an internet gateway."
    }
  }
}

resource "aws_eip_association" "carta" {
  instance_id   = aws_instance.carta.id
  allocation_id = aws_eip.carta.id
}

# A failed provisioner taints only this resource, so apply fails while every
# AWS resource stays in state for `terraform destroy` or a re-apply.
resource "terraform_data" "readiness" {
  triggers_replace = [aws_instance.carta.id, aws_eip_association.carta.id]

  provisioner "local-exec" {
    interpreter = ["PowerShell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File"]
    command     = "${path.module}/scripts/wait-for-ready.ps1"

    environment = {
      CARTA_PUBLIC_IP        = aws_eip.carta.public_ip
      CARTA_STATUS_PARAMETER = local.status_parameter_name
      CARTA_AWS_REGION       = var.aws_region
    }
  }
}
