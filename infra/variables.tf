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
