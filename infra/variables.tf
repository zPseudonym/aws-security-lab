variable "region" {
  description = "AWS region for all resources"
  type        = string
  default     = "us-east-1"
}

variable "budget_email" {
  description = "Recipient of budget alerts"
  type        = string
  sensitive   = true
}

variable "ssh_public_key" {
  description = "Public SSH key for the database server"
  type        = string

  validation {
    condition     = startswith(var.ssh_public_key, "ssh-")
    error_message = "Use the content of the .pub file, not the private key."
  }
}
