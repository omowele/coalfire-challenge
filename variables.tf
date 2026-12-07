variable "region" {
  type    = string
  default = "us-east-1"
}

variable "name" {
  type    = string
  default = "sre-challenge"
}

variable "admin_cidr" {
  description = "Single IP/network allowed to SSH to the management host, e.g. 203.0.113.10/32"
  type        = string

  validation {
    condition     = can(cidrhost(var.admin_cidr, 0)) && var.admin_cidr != "0.0.0.0/0"
    error_message = "admin_cidr must be a valid CIDR and not 0.0.0.0/0."
  }
}

variable "ssh_public_key" {
  description = "Public key installed on all instances"
  type        = string
}

variable "alarm_email" {
  description = "Email address that receives alarm notifications (confirm the subscription email)."
  type        = string
  default     = ""
}