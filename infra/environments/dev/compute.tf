data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

# Separate encrypted volume for Redis data; survives instance replacement
resource "aws_ebs_volume" "redis" {
  availability_zone = var.availability_zone
  size              = 10
  type              = "gp3"
  encrypted         = true
  tags              = { Name = "carta-${var.environment}-redis" }

  lifecycle { prevent_destroy = true }
}

resource "aws_instance" "host" {
  ami                    = data.aws_ssm_parameter.al2023.value
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.public.id
  vpc_security_group_ids = [aws_security_group.host.id]
  iam_instance_profile   = aws_iam_instance_profile.ec2.name

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required" # IMDSv2 only
  }

  root_block_device {
    volume_size = 20
    volume_type = "gp3"
    encrypted   = true
  }

  user_data = templatefile("${path.module}/user_data.sh.tpl", {
    volume_id_nodash = replace(aws_ebs_volume.redis.id, "-", "")
  })

  tags = { Name = "carta-${var.environment}" }

  # Explicit on purpose: a newer AMI or edited user data must NOT silently
  # replace the host. Replace deliberately with `terraform apply -replace=...`.
  lifecycle {
    ignore_changes = [ami, user_data]
  }
}

resource "aws_volume_attachment" "redis" {
  device_name                    = "/dev/sdf"
  volume_id                      = aws_ebs_volume.redis.id
  instance_id                    = aws_instance.host.id
  stop_instance_before_detaching = true
}

resource "aws_eip" "host" {
  domain = "vpc"
  tags   = { Name = "carta-${var.environment}" }
}

resource "aws_eip_association" "host" {
  instance_id   = aws_instance.host.id
  allocation_id = aws_eip.host.id
}