output "instance_id" {
  description = "EC2 instance id."
  value       = aws_instance.vm.id
}

output "instance_public_ip" {
  description = "Public IPv4 address of the instance."
  value       = aws_instance.vm.public_ip
}

output "instance_private_ip" {
  description = "Private IPv4 address of the instance."
  value       = aws_instance.vm.private_ip
}

output "instance_ipv6_addresses" {
  description = "IPv6 addresses assigned to the instance."
  value       = aws_instance.vm.ipv6_addresses
}

output "host_certificate_principals" {
  description = "Principals embedded in the signed SSH host certificate."
  value       = split(",", local.host_principals_csv)
}

output "host_public_key_path" {
  description = "Local path of the downloaded host public key."
  value       = local.host_public_key_local_path
}

output "host_certificate_path" {
  description = "Local path of the signed SSH host certificate."
  value       = local.host_cert_local_path
}

output "host_certificate_inspection_path" {
  description = "Local path of `ssh-keygen -L` output for the certificate."
  value       = local.host_cert_meta_local_path
}

output "ssm_public_key_parameter" {
  description = "SSM parameter where the instance published its host public key."
  value       = local.ssm_pub_key_param
}

output "ssm_certificate_parameter" {
  description = "SSM parameter where the signed host certificate was published."
  value       = local.ssm_cert_param
}
