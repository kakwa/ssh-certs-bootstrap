variable "ssh_host_ca_private_key_path" {
  description = "Local path to the SSH host CA private key used for signing."
  type        = string
}

variable "ssh_host_ca_public_key" {
  description = "SSH host CA public key contents."
  type        = string

  validation {
    condition     = trimspace(var.ssh_host_ca_public_key) != ""
    error_message = "ssh_host_ca_public_key must be set."
  }
}

variable "ssh_user_ca_public_key" {
  description = "SSH user CA public key contents."
  type        = string

  validation {
    condition     = trimspace(var.ssh_user_ca_public_key) != ""
    error_message = "ssh_user_ca_public_key must be set."
  }
}
