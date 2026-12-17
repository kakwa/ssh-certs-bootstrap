output "vm_id" {
  description = "Proxmox VMID of the created VM."
  value       = proxmox_virtual_environment_vm.vm.vm_id
}

output "vm_name" {
  description = "Name of the created VM."
  value       = proxmox_virtual_environment_vm.vm.name
}

output "host_certificate_principals" {
  description = "Principals embedded in the signed SSH host certificate."
  value       = local.host_principals
}

output "host_public_key_path" {
  description = "Local path where the guest host public key was downloaded."
  value       = local_sensitive_file.host_public_key.filename
}

output "host_certificate_path" {
  description = "Local path of the signed SSH host certificate."
  value       = local.host_cert_local_path
}

output "host_certificate_inspection_path" {
  description = "Local path containing `ssh-keygen -L` output for the signed certificate."
  value       = local.host_cert_meta_local_path
}

output "user_certificate_principals" {
  description = "Principals accepted for the default cloud-init user for SSH user-certificate auth."
  value       = local.user_principals
}

output "guest_host_key_path" {
  description = "Guest path of the SSH host public key that was signed."
  value       = var.guest_host_key_path
}

output "vm_ipv4_addresses" {
  description = "IPv4 addresses of the VM, keyed by guest interface name (collected by the cloud-init bootstrap resource via the guest agent)."
  value       = proxmox_cloudinit_bootstrap.vm.ipv4_addresses
}

output "vm_ipv4_address_list" {
  description = "All IPv4 addresses of the VM as a flat list."
  value       = flatten(values(proxmox_cloudinit_bootstrap.vm.ipv4_addresses))
}
