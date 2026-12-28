provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project   = "aws-security-lab"
      ManagedBy = "terraform"
    }
  }

  # Set by the account owner, not by this code.
  ignore_tags {
    keys = ["aws-apn-id"]
  }
}
