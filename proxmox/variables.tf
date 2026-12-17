variable "proxmox_endpoint" {
  description = "Proxmox API endpoint, e.g. https://proxmox.example:8006"
  type        = string
}

variable "proxmox_api_token" {
  description = "Proxmox API token in the form USER@REALM!TOKENID=SECRET"
  type        = string
  sensitive   = true
}

variable "proxmox_insecure" {
  description = "Skip TLS verification for the Proxmox API (not recommended)."
  type        = bool
  default     = false
}

variable "proxmox_node" {
  description = "Proxmox node name where the VM will run."
  type        = string
}

variable "image_datastore" {
  description = "Proxmox datastore for downloaded cloud images (must support 'import' content, e.g. local)."
  type        = string
  default     = "local"
}

variable "debian_image_url" {
  description = "Debian cloud image URL."
  type        = string
  default     = "https://cloud.debian.org/images/cloud/trixie/latest/debian-13-generic-amd64.qcow2"
}

variable "debian_image_filename" {
  description = "Debian cloud image filename as stored on the PVE node."
  type        = string
  default     = "debian-13-generic-amd64.qcow2"
}

variable "vm_name" {
  description = "Name of the VM to create."
  type        = string
  default     = "ssh-cert-demo"
}

variable "vm_id" {
  description = "Optional VMID for the cloned VM. Leave null to let Proxmox choose."
  type        = number
  default     = null
}

variable "vm_cpu_cores" {
  description = "Number of vCPU cores."
  type        = number
  default     = 2
}

variable "vm_memory_mb" {
  description = "Memory size in MiB."
  type        = number
  default     = 2048
}

variable "vm_disk_datastore" {
  description = "Datastore for the VM disk (e.g. local-lvm)."
  type        = string
  default     = "local-lvm"
}

variable "vm_disk_size_gb" {
  description = "Disk size in GiB."
  type        = number
  default     = 20
}

variable "vm_network_bridge" {
  description = "Bridge to attach the VM NIC to."
  type        = string
  default     = "vmbr0"
}

variable "ci_user" {
  description = "Cloud-init default user."
  type        = string
  default     = "debian"
}

variable "ci_ssh_authorized_keys" {
  description = "SSH public keys to inject via cloud-init for the default user."
  type        = list(string)
  default     = []
}

variable "ci_ipv4_address" {
  description = "IPv4 address in CIDR notation or 'dhcp'."
  type        = string
  default     = "dhcp"
}

variable "ci_ipv4_gateway" {
  description = "IPv4 gateway. Required when ci_ipv4_address is static."
  type        = string
  default     = null
}

variable "vm_domain" {
  description = "DNS domain used to construct a host FQDN principal."
  type        = string
  default     = "example.internal"
}

variable "host_certificate_principals" {
  description = "Principals to embed in the SSH host certificate. Defaults to VM name and FQDN."
  type        = list(string)
  default     = []
}

variable "host_certificate_validity" {
  description = "ssh-keygen validity interval (e.g. -1h:+52w). Defaults to a 30-minute window to demonstrate short-lived certificates."
  type        = string
  default     = "-1h:+30m"
}

variable "ssh_host_ca_private_key_path" {
  description = "Local path to the SSH host CA private key used for signing. Keep this protected."
  type        = string
}

variable "ssh_host_ca_public_key" {
  description = "SSH host CA public key (contents). Installed on the VM for reference/configuration."
  type        = string

  validation {
    condition     = trimspace(var.ssh_host_ca_public_key) != ""
    error_message = "ssh_host_ca_public_key must be set."
  }
}

variable "guest_host_key_path" {
  description = "Path to the host public key generated on the guest. The default matches the common sshd default key."
  type        = string
  default     = "/etc/ssh/ssh_host_ed25519_key.pub"
}

variable "guest_host_cert_path" {
  description = "Path where the signed host certificate will be installed on the guest."
  type        = string
  default     = "/etc/ssh/ssh_host_ed25519_key-cert.pub"
}

variable "ssh_user_ca_public_key" {
  description = "SSH user CA public key. sshd is configured to trust user certificates signed by this CA."
  type        = string

  validation {
    condition     = trimspace(var.ssh_user_ca_public_key) != ""
    error_message = "ssh_user_ca_public_key must be set."
  }
}

variable "guest_user_ca_path" {
  description = "Path where the SSH user CA public key will be installed on the guest."
  type        = string
  default     = "/etc/ssh/ssh_user_ca.pub"
}

variable "ci_user_certificate_principals" {
  description = "Principals allowed for the default cloud-init user for SSH user-certificate auth. Defaults to [ci_user]."
  type        = list(string)
  default     = []
}

variable "guest_agent_ready_max_retries" {
  description = "Number of retries when waiting for the QEMU guest agent to become ready."
  type        = number
  default     = 60
}

variable "guest_agent_ready_retry_interval_seconds" {
  description = "Seconds to wait between guest-agent readiness retries."
  type        = number
  default     = 5
}

variable "guest_agent_file_read_max_retries" {
  description = "Number of retries when reading files from the guest via the QEMU guest agent."
  type        = number
  default     = 60
}

variable "guest_agent_file_read_retry_interval_seconds" {
  description = "Seconds to wait between guest-agent file-read retries."
  type        = number
  default     = 5
}

variable "guest_agent_file_write_max_retries" {
  description = "Number of retries when writing files to the guest via the QEMU guest agent."
  type        = number
  default     = 20
}

variable "guest_agent_file_write_retry_interval_seconds" {
  description = "Seconds to wait between guest-agent file-write retries."
  type        = number
  default     = 3
}
