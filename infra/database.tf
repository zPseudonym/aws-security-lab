# Intentional: outdated Ubuntu 20.04 image from June 2025, out of standard support.
data "aws_ami" "ubuntu" {
  owners = ["099720109477"] # Canonical

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd/ubuntu-focal-20.04-amd64-server-20250624"]
  }
}

resource "aws_key_pair" "db" {
  key_name   = "aws-security-lab"
  public_key = var.ssh_public_key
}

resource "aws_security_group" "db" {
  name        = "aws-security-lab-db"
  description = "MongoDB server"
  vpc_id      = module.vpc.vpc_id
}

# Intentional: SSH is open to the internet.
resource "aws_vpc_security_group_ingress_rule" "db_ssh" {
  security_group_id = aws_security_group.db.id
  description       = "SSH from anywhere"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 22
  to_port           = 22
}

# Pods get their addresses from the private subnets.
resource "aws_vpc_security_group_ingress_rule" "db_mongodb" {
  for_each = toset(module.vpc.private_subnets_cidr_blocks)

  security_group_id = aws_security_group.db.id
  description       = "MongoDB from private subnets"
  cidr_ipv4         = each.value
  ip_protocol       = "tcp"
  from_port         = 27017
  to_port           = 27017
}

resource "aws_vpc_security_group_egress_rule" "db_all" {
  security_group_id = aws_security_group.db.id
  description       = "All outbound"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

data "aws_iam_policy_document" "db_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "db" {
  name                 = "aws-security-lab-db"
  assume_role_policy   = data.aws_iam_policy_document.db_assume.json
  permissions_boundary = aws_iam_policy.db_boundary.arn
}

# Intentional: the server can create and delete EC2 instances.
# The boundary in controls.tf limits size and region.
resource "aws_iam_role_policy_attachment" "db_ec2_full" {
  role       = aws_iam_role.db.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonEC2FullAccess"
}

data "aws_iam_policy_document" "db" {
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
}

resource "aws_iam_role_policy" "db" {
  name   = "backup-and-passwords"
  role   = aws_iam_role.db.id
  policy = data.aws_iam_policy_document.db.json
}

resource "aws_iam_instance_profile" "db" {
  name = "aws-security-lab-db"
  role = aws_iam_role.db.name
}

resource "aws_instance" "db" {
  ami           = data.aws_ami.ubuntu.id
  instance_type = "t3.small"
  key_name      = aws_key_pair.db.key_name

  # Intentional: the database server sits in a public subnet.
  subnet_id                   = module.vpc.public_subnets[0]
  associate_public_ip_address = true
  private_ip                  = "10.0.0.10"
  vpc_security_group_ids      = [aws_security_group.db.id]
  iam_instance_profile        = aws_iam_instance_profile.db.name

  user_data = templatefile("${path.module}/templates/db-init.sh.tftpl", {
    region           = var.region
    bucket           = aws_s3_bucket.backup.id
    parameter_prefix = local.mongodb_parameter_prefix
  })
  user_data_replace_on_change = true

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = 20
    encrypted   = true
  }

  tags = {
    Name = "aws-security-lab-db"
  }

  # The setup script needs network, permissions and passwords on first boot.
  depends_on = [
    module.vpc,
    aws_iam_role_policy.db,
    aws_ssm_parameter.mongodb,
    aws_vpc_security_group_egress_rule.db_all,
  ]
}
