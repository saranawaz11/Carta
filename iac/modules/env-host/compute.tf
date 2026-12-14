# Canonical's public parameter always points at the current Ubuntu 24.04 LTS image.
# (SSM agent is preinstalled on Canonical AMIs; Docker is installed by user data.)
data "aws_ssm_parameter" "ubuntu_ami" {
  name = "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

resource "aws_instance" "host" {
  ami           = data.aws_ssm_parameter.ubuntu_ami.insecure_value
  instance_type = var.instance_type

  subnet_id              = aws_subnet.public.id
  vpc_security_group_ids = [aws_security_group.host.id]
  iam_instance_profile   = var.instance_profile_name

  # Temporary public IP so first-boot updates work before the Elastic IP attaches.
  associate_public_ip_address = true

  disable_api_termination = var.termination_protection

  user_data = templatefile("${path.module}/user_data.sh.tftpl", {
    redis_volume_id_nodash = replace(aws_ebs_volume.redis.id, "-", "")
    app_name               = local.app_name
    redis_label            = "${substr(local.app_name, 0, 10)}-redis"
  })
  user_data_replace_on_change = false

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required" # IMDSv2 only
    http_put_response_hop_limit = 1          # containers cannot reach instance credentials
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_gb
    encrypted             = true
    delete_on_termination = true # root disk is disposable; data lives on the Redis volume
  }

  volume_tags = { Name = "${local.name}-root" }
  tags        = { Name = local.name }

  # A new AMI release or an edited user-data script does NOT replace the host.
  # To rebuild deliberately: terraform apply -replace=module.host.aws_instance.host
  lifecycle {
    ignore_changes = [ami, user_data]
  }
}

# Separate resources, so the public IP survives instance replacement.
resource "aws_eip" "host" {
  domain = "vpc"

  tags = { Name = local.name }

  depends_on = [aws_internet_gateway.this]
}

resource "aws_eip_association" "host" {
  instance_id   = aws_instance.host.id
  allocation_id = aws_eip.host.id
}