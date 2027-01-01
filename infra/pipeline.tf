locals {
  # Immutable format with owner and repository ID, used by GitHub for repositories created after 2026-07-15.
  github_repository    = "zPseudonym@80011395/aws-security-lab@1514012867"
  github_repository_id = "1514012867"
  github_oidc_host     = "token.actions.githubusercontent.com"

  # Which workflow runs may use which role.
  pipeline_subjects = {
    plan  = "repo:${local.github_repository}:pull_request"
    apply = "repo:${local.github_repository}:environment:infrastructure"
    app   = "repo:${local.github_repository}:environment:app"
  }
}

# GitHub proves its identity with short-lived tokens, so there are no stored AWS keys.
resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://${local.github_oidc_host}"
  client_id_list = ["sts.amazonaws.com"]
}

data "aws_iam_policy_document" "pipeline_assume" {
  for_each = local.pipeline_subjects

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_host}:sub"
      values   = [each.value]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_host}:repository_id"
      values   = [local.github_repository_id]
    }

    # Roles that change something only work from the main branch.
    dynamic "condition" {
      for_each = each.key == "plan" ? [] : ["refs/heads/main"]

      content {
        test     = "StringEquals"
        variable = "${local.github_oidc_host}:ref"
        values   = [condition.value]
      }
    }
  }
}

resource "aws_iam_role" "pipeline" {
  for_each = local.pipeline_subjects

  name               = "aws-security-lab-pipeline-${each.key}"
  assume_role_policy = data.aws_iam_policy_document.pipeline_assume[each.key].json
}

# Plan: reads the state and looks up the image and zones, nothing else.
data "aws_iam_policy_document" "pipeline_plan" {
  statement {
    sid       = "ReadState"
    actions   = ["s3:GetObject"]
    resources = ["arn:${data.aws_partition.current.partition}:s3:::${var.state_bucket}/infra/terraform.tfstate"]
  }

  statement {
    sid       = "FindState"
    actions   = ["s3:ListBucket"]
    resources = ["arn:${data.aws_partition.current.partition}:s3:::${var.state_bucket}"]
  }

  statement {
    sid       = "LookUp"
    actions   = ["ec2:DescribeAvailabilityZones", "ec2:DescribeImages"]
    resources = ["*"]
  }

  # The EKS module looks up the role that runs Terraform.
  statement {
    sid       = "ReadOwnRole"
    actions   = ["iam:GetRole"]
    resources = [aws_iam_role.pipeline["plan"].arn]
  }
}

resource "aws_iam_role_policy" "pipeline_plan" {
  name   = "read-state"
  role   = aws_iam_role.pipeline["plan"].id
  policy = data.aws_iam_policy_document.pipeline_plan.json
}

# Apply: manages IAM, network and cluster, so it needs full access.
# The main branch and a manual approval protect it.
resource "aws_iam_role_policy_attachment" "pipeline_apply" {
  role       = aws_iam_role.pipeline["apply"].name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/AdministratorAccess"
}

# App: pushes one image and finds the cluster. Its rights inside the cluster are in cluster.tf.
data "aws_iam_policy_document" "pipeline_app" {
  statement {
    sid       = "RegistryLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid = "PushImage"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:CompleteLayerUpload",
      "ecr:DescribeImages",
      "ecr:GetDownloadUrlForLayer",
      "ecr:InitiateLayerUpload",
      "ecr:PutImage",
      "ecr:UploadLayerPart",
    ]
    resources = [aws_ecr_repository.tasky.arn]
  }

  statement {
    sid       = "FindCluster"
    actions   = ["eks:DescribeCluster"]
    resources = [module.eks.cluster_arn]
  }
}

resource "aws_iam_role_policy" "pipeline_app" {
  name   = "push-image-and-find-cluster"
  role   = aws_iam_role.pipeline["app"].id
  policy = data.aws_iam_policy_document.pipeline_app.json
}
