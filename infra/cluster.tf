module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "21.31.0"

  name               = "aws-security-lab"
  kubernetes_version = "1.36"

  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.private_subnets

  # Auto Mode: AWS runs the nodes, storage and load balancer controllers.
  compute_config = {
    enabled    = true
    node_pools = ["general-purpose", "system"]
  }

  # kubectl and the pipeline need the public endpoint. Access still requires IAM.
  endpoint_public_access  = true
  endpoint_private_access = true

  # Named here, because the module would otherwise give the admin rights
  # to whoever runs Terraform last, for example the pipeline.
  enable_cluster_creator_admin_permissions = false
  access_entries = {
    cluster_creator = {
      principal_arn = "arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:user/${var.cluster_admin_user}"

      policy_associations = {
        admin = {
          policy_arn   = "arn:${data.aws_partition.current.partition}:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
          access_scope = { type = "cluster" }
        }
      }
    }

    # The app pipeline may only change its own namespace.
    app_pipeline = {
      principal_arn = aws_iam_role.pipeline["app"].arn

      policy_associations = {
        edit = {
          policy_arn = "arn:${data.aws_partition.current.partition}:eks::aws:cluster-access-policy/AmazonEKSEditPolicy"
          access_scope = {
            type       = "namespace"
            namespaces = ["tasky"]
          }
        }
      }
    }
  }

  enabled_log_types                      = ["api", "audit", "authenticator"]
  cloudwatch_log_group_retention_in_days = 14

  # EKS encrypts all Kubernetes data with an AWS owned key by default.
  create_kms_key    = false
  encryption_config = null

  # Auto Mode does not need these.
  create_node_security_group = false
  enable_irsa                = false
}
