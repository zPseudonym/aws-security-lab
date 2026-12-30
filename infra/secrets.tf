locals {
  mongodb_users = toset(["admin", "app", "backup"])

  # Names starting with "aws" are reserved.
  mongodb_parameter_prefix = "/security-lab/mongodb"
}

# Ephemeral values and write-only arguments keep the passwords out of state and plan files.
ephemeral "random_password" "mongodb" {
  for_each = local.mongodb_users

  length  = 32
  special = false
}

resource "aws_ssm_parameter" "mongodb" {
  for_each = local.mongodb_users

  name     = "${local.mongodb_parameter_prefix}/${each.key}"
  type     = "SecureString"
  value_wo = ephemeral.random_password.mongodb[each.key].result

  # Increase to write new passwords. The database keeps the old ones until it is rebuilt.
  value_wo_version = 1
}

# Signs the login tokens of the app.
ephemeral "random_password" "session_key" {
  length  = 48
  special = false
}

resource "aws_ssm_parameter" "session_key" {
  name             = "/security-lab/app/session-key"
  type             = "SecureString"
  value_wo         = ephemeral.random_password.session_key.result
  value_wo_version = 1
}
