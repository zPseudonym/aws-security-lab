# Preventive control: a ceiling for the rights of the database server.
# It grants nothing itself. The server can still create VMs, but only small ones in this region.
data "aws_iam_policy_document" "db_boundary" {
  statement {
    sid       = "Ec2InThisRegion"
    actions   = ["ec2:*"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [var.region]
    }
  }

  statement {
    sid       = "OnlySmallServers"
    effect    = "Deny"
    actions   = ["ec2:RunInstances"]
    resources = ["arn:${data.aws_partition.current.partition}:ec2:*:*:instance/*"]

    condition {
      test     = "StringNotEquals"
      variable = "ec2:InstanceType"
      values   = ["t3.micro", "t3.small"]
    }
  }

  # Other calls that lead to larger servers.
  statement {
    sid    = "NoWayAround"
    effect = "Deny"
    actions = [
      "ec2:CreateFleet",
      "ec2:ModifyInstanceAttribute",
      "ec2:RequestSpotFleet",
      "ec2:RequestSpotInstances",
    ]
    resources = ["*"]
  }

  statement {
    sid       = "WriteBackups"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.backup.arn}/*"]
  }

  statement {
    sid       = "ReadOwnPasswords"
    actions   = ["ssm:GetParameter"]
    resources = [for parameter in aws_ssm_parameter.mongodb : parameter.arn]
  }

  statement {
    sid       = "DecryptOwnPasswords"
    actions   = ["kms:Decrypt"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["ssm.${var.region}.amazonaws.com"]
    }
  }
}

resource "aws_iam_policy" "db_boundary" {
  name        = "aws-security-lab-db-boundary"
  description = "Upper limit for the rights of the database server"
  policy      = data.aws_iam_policy_document.db_boundary.json
}

# Detective control: GuardDuty looks for attacks in logs.
resource "aws_guardduty_detector" "main" {
  enable                       = true
  finding_publishing_frequency = "FIFTEEN_MINUTES"
}

# A new detector starts with most features, so the unused ones are turned off here.
resource "aws_guardduty_detector_feature" "main" {
  for_each = {
    S3_DATA_EVENTS         = "ENABLED"
    EKS_AUDIT_LOGS         = "ENABLED"
    EBS_MALWARE_PROTECTION = "DISABLED"
    LAMBDA_NETWORK_LOGS    = "DISABLED"
    RDS_LOGIN_EVENTS       = "DISABLED"
  }

  detector_id = aws_guardduty_detector.main.id
  name        = each.key
  status      = each.value
}

# Detective control: AWS Config finds risky settings.
data "aws_iam_policy_document" "config_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["config.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

resource "aws_iam_role" "config" {
  name               = "aws-security-lab-config"
  assume_role_policy = data.aws_iam_policy_document.config_assume.json
}

resource "aws_iam_role_policy_attachment" "config" {
  role       = aws_iam_role.config.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/service-role/AWS_ConfigRole"
}

data "aws_iam_policy_document" "config" {
  statement {
    sid       = "WriteHistory"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.audit.arn}/config/AWSLogs/${data.aws_caller_identity.current.account_id}/*"]
  }

  statement {
    sid       = "FindBucket"
    actions   = ["s3:GetBucketAcl", "s3:ListBucket"]
    resources = [aws_s3_bucket.audit.arn]
  }
}

resource "aws_iam_role_policy" "config" {
  name   = "write-history"
  role   = aws_iam_role.config.id
  policy = data.aws_iam_policy_document.config.json
}

# Records only the types that the rules need, because every record costs money.
resource "aws_config_configuration_recorder" "main" {
  name     = "aws-security-lab"
  role_arn = aws_iam_role.config.arn

  recording_group {
    all_supported = false
    resource_types = [
      "AWS::EC2::Instance",
      "AWS::EC2::SecurityGroup",
      "AWS::S3::Bucket",
    ]
  }
}

resource "aws_config_delivery_channel" "main" {
  name           = "aws-security-lab"
  s3_bucket_name = aws_s3_bucket.audit.id
  s3_key_prefix  = "config"

  depends_on = [
    aws_config_configuration_recorder.main,
    aws_iam_role_policy.config,
    aws_iam_role_policy_attachment.config,
  ]
}

resource "aws_config_configuration_recorder_status" "main" {
  name       = aws_config_configuration_recorder.main.name
  is_enabled = true

  depends_on = [aws_config_delivery_channel.main]
}

resource "aws_config_config_rule" "main" {
  for_each = {
    public-bucket = "S3_BUCKET_PUBLIC_READ_PROHIBITED"
    public-server = "EC2_INSTANCE_NO_PUBLIC_IP"
    public-ssh    = "INCOMING_SSH_DISABLED"
  }

  name = "aws-security-lab-${each.key}"

  source {
    owner             = "AWS"
    source_identifier = each.value
  }

  depends_on = [aws_config_configuration_recorder_status.main]
}
