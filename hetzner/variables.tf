variable "hcloud_token" {
  description = "Hetzner Cloud API token (Cloud Console → Security → API tokens). Keep this protected."
  type        = string
  sensitive   = true
}

variable "ssh_ingress_cidr_blocks" {
  description = "CIDR blocks allowed to reach port 22. Empty (default) keeps SSH closed; set your workstation IP/CIDR to connect."
  type        = list(string)
  default     = []
}

variable "ssh_host_ca_private_key_path" {
  description = "Local path to the SSH host CA private key used for signing. Keep this protected."
  type        = string
}

variable "ssh_host_ca_public_key" {
  description = "SSH host CA public key (contents). Installed on the server for reference/configuration."
  type        = string

  validation {
    condition     = trimspace(var.ssh_host_ca_public_key) != ""
    error_message = "ssh_host_ca_public_key must be set."
  }
}

variable "ssh_user_ca_public_key" {
  description = "SSH user CA public key. sshd is configured to trust user certificates signed by this CA."
  type        = string

  validation {
    condition     = trimspace(var.ssh_user_ca_public_key) != ""
    error_message = "ssh_user_ca_public_key must be set."
  }
}
