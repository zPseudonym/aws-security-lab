data "aws_availability_zones" "available" {
  state = "available"

  # EKS cannot place its control plane in use1-az3.
  exclude_zone_ids = ["use1-az3"]
}

locals {
  azs = slice(data.aws_availability_zones.available.names, 0, 2)
}

module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "6.9.0"

  name = "aws-security-lab"
  cidr = "10.0.0.0/16"
  azs  = local.azs

  public_subnets  = ["10.0.0.0/24", "10.0.1.0/24"]
  private_subnets = ["10.0.16.0/20", "10.0.32.0/20"]

  # One NAT gateway keeps costs low, at the price of zone redundancy.
  enable_nat_gateway = true
  single_nat_gateway = true

  enable_dns_support   = true
  enable_dns_hostnames = true

  # EKS uses these tags to find subnets for load balancers.
  public_subnet_tags = {
    "kubernetes.io/role/elb" = "1"
  }

  private_subnet_tags = {
    "kubernetes.io/role/internal-elb" = "1"
  }
}
