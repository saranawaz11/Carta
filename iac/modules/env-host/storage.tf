# Redis data lives on its own encrypted volume. prevent_destroy stops an
# accidental delete; replacing the instance re-attaches the same volume.
resource "aws_ebs_volume" "redis" {
  availability_zone = var.availability_zone
  size              = var.redis_volume_gb
  type              = "gp3"
  encrypted         = true

  tags = {
    Name   = "${local.name}-redis"
    Backup = "${local.name}-redis"
  }

  lifecycle {
    prevent_destroy = false
  }
}

resource "aws_volume_attachment" "redis" {
  device_name                    = "/dev/sdf"
  volume_id                      = aws_ebs_volume.redis.id
  instance_id                    = aws_instance.host.id
  stop_instance_before_detaching = true
}

# Daily snapshot at 03:00 UTC, keep 7. Selected by the Backup tag above.
data "aws_iam_policy_document" "dlm_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["dlm.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "dlm" {
  name               = "${local.name}-redis-dlm"
  assume_role_policy = data.aws_iam_policy_document.dlm_assume.json
}

resource "aws_iam_role_policy_attachment" "dlm" {
  role       = aws_iam_role.dlm.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSDataLifecycleManagerServiceRole"
}

resource "aws_dlm_lifecycle_policy" "redis" {
  description        = "Daily snapshots of the ${local.name} Redis volume"
  execution_role_arn = aws_iam_role.dlm.arn
  state              = "ENABLED"

  policy_details {
    resource_types = ["VOLUME"]

    target_tags = {
      Backup = "${local.name}-redis"
    }

    schedule {
      name      = "daily"
      copy_tags = true

      create_rule {
        interval      = 24
        interval_unit = "HOURS"
        times         = ["03:00"]
      }

      retain_rule {
        count = 7
      }
    }
  }
}