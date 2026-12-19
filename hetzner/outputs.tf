output "server_id" {
  description = "Hetzner Cloud server id of the created server."
  value       = hcloud_server.vm.id
}

output "server_name" {
  description = "Name of the created server."
  value       = local.instance_name
}

output "host_certificate_principals" {
  description = "Principals embedded in the signed SSH host certificate."
  value       = local.host_principals
}

output "host_public_key_path" {
  description = "Local path where the server host public key was downloaded."
  value       = local.host_public_key_local_path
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
  value       = local.guest_host_key_path
}

output "server_ipv4_address" {
  description = "Public IPv4 address of the server (only reachable when ssh_ingress_cidr_blocks allows it)."
  value       = hcloud_server.vm.ipv4_address
}

output "server_ipv6_address" {
  description = "Public IPv6 address of the server."
  value       = hcloud_server.vm.ipv6_address
}

output "exchange_broker_url" {
  description = "Base URL of the external exchange broker used for this run."
  value       = local.broker_url
}

output "exchange_uuid" {
  description = "Short-lived shared UUID of this run's broker exchange (broker-side TTL expires the blobs shortly after the exchange)."
  value       = random_uuid.exchange.id
}
