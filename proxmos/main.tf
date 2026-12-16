locals {
  host_principals = length(var.host_certificate_principals) > 0 ? var.host_certificate_principals : [
    var.vm_name,
    "${var.vm_name}.${var.vm_domain}",
  ]

  host_principals_csv = join(",", local.host_principals)

  user_principals = length(var.ci_user_certificate_principals) > 0 ? var.ci_user_certificate_principals : [var.ci_user]

  # Used to force re-signing/publishing when the VM is recreated.
  vm_instance_id = proxmox_virtual_environment_vm.vm.id

  proxmox_api_base = "${trimright(var.proxmox_endpoint, "/")}/api2/json"
  guest_agent_base = "${local.proxmox_api_base}/nodes/${var.proxmox_node}/qemu/${proxmox_virtual_environment_vm.vm.vm_id}/agent"
  proxmox_auth_headers = {
    Authorization = "PVEAPIToken=${var.proxmox_api_token}"
  }

  host_public_key_local_path = "${path.module}/.generated/${var.vm_name}/ssh_host_ed25519_key.pub"
  host_cert_local_path       = "${path.module}/.generated/${var.vm_name}/ssh_host_ed25519_key.cert.pub"
  host_cert_meta_local_path  = "${path.module}/.generated/${var.vm_name}/ssh_host_ed25519_key.cert.txt"

  # The guest agent file-write endpoint expects file content as form data.
  # We use the provider's multipart support for the signed certificate file and
  # send a small text flag file as a plain request body.
  cert_ready_flag = "ready\n"
}

provider "proxmox" {
  endpoint  = var.proxmox_endpoint
  api_token = var.proxmox_api_token
  insecure  = var.proxmox_insecure
}

provider "terracurl" {
  # Per-request TLS settings are used below so this works with self-signed PVE.
}

# Debian cloud image, downloaded on the PVE node to `local` (dir storage).
# The VM imports its boot disk from this file into the target VM datastore.
resource "proxmox_virtual_environment_download_file" "debian" {
  node_name    = var.proxmox_node
  datastore_id = var.image_datastore
  content_type = "import"
  file_name    = var.debian_image_filename
  url          = var.debian_image_url
}

# Render cloud-init user-data. The guest generates its own host key and waits
# for the signed host certificate before enabling sshd.
resource "proxmox_virtual_environment_file" "cloud_init_user_data" {
  content_type = "snippets"
  datastore_id = var.image_datastore
  node_name    = var.proxmox_node

  source_raw {
    data = templatefile("${path.module}/cloud-init/user-data.tftpl", {
      hostname                    = var.vm_name
      fqdn                        = "${var.vm_name}.${var.vm_domain}"
      ci_user                     = var.ci_user
      ssh_authorized_keys         = var.ci_ssh_authorized_keys
      ca_public_key               = trimspace(var.ssh_host_ca_public_key)
      guest_host_key_path         = var.guest_host_key_path
      guest_host_key_path_no_pub  = trimsuffix(var.guest_host_key_path, ".pub")
      guest_host_cert_path        = var.guest_host_cert_path
      user_ca_public_key          = trimspace(var.ssh_user_ca_public_key)
      guest_user_ca_path          = var.guest_user_ca_path
      user_certificate_principals = local.user_principals
    })

    file_name = "${var.vm_name}-user-data.yaml"
  }
}

# 1) OpenTofu creates the VM: Proxmox clones/imports the Debian cloud image and injects Cloud-Init.
resource "proxmox_virtual_environment_vm" "vm" {
  name      = var.vm_name
  node_name = var.proxmox_node
  vm_id     = var.vm_id

  # qemu-guest-agent must be present in the image/template for agent file-read/write.
  # Debian cloud images do not always include it by default; see cloud-init runcmd below.
  agent {
    enabled = true

    # Do not block VM creation on agent networking; cloud-init is still configuring the guest.
    wait_for_ip {
      disabled = true
    }
  }

  # We intentionally do not wait for SSH/network; we use the Proxmox guest agent API.
  stop_on_destroy = true

  cpu {
    cores = var.vm_cpu_cores
    type  = "x86-64-v2-AES"
  }

  memory {
    dedicated = var.vm_memory_mb
  }

  disk {
    datastore_id = var.vm_disk_datastore
    interface    = "scsi0"
    size         = var.vm_disk_size_gb
    import_from  = proxmox_virtual_environment_download_file.debian.id
  }

  network_device {
    bridge = var.vm_network_bridge
  }

  initialization {
    datastore_id      = var.vm_disk_datastore
    user_data_file_id = proxmox_virtual_environment_file.cloud_init_user_data.id

    user_account {
      username = var.ci_user
      keys     = var.ci_ssh_authorized_keys
    }

    ip_config {
      ipv4 {
        address = var.ci_ipv4_address
        gateway = var.ci_ipv4_gateway
      }
    }
  }

  startup {
    order = 1
  }
}

# 4) Wait for the QEMU Guest Agent to be ready (trusted management channel).
# Uses Proxmox API: GET /nodes/{node}/qemu/{vmid}/agent/info
resource "terracurl_request" "wait_for_guest_agent" {
  name           = "wait-for-guest-agent-${local.vm_instance_id}"
  url            = "${local.guest_agent_base}/info"
  method         = "GET"
  response_codes = [200]
  headers        = local.proxmox_auth_headers

  skip_tls_verify = var.proxmox_insecure
  max_retry       = var.guest_agent_ready_max_retries
  retry_interval  = var.guest_agent_ready_retry_interval_seconds

  # No remote side-effect to clean up.
  skip_destroy = true

  depends_on = [proxmox_virtual_environment_vm.vm]
}

# 3) + 4) Guest publishes its public key; OpenTofu retrieves it through the
# Proxmox REST API (qemu guest agent file-read).
# GET /nodes/{node}/qemu/{vmid}/agent/file-read?file=...
resource "terracurl_request" "fetch_host_public_key" {
  name           = "fetch-host-public-key-${local.vm_instance_id}"
  url            = "${local.guest_agent_base}/file-read"
  method         = "GET"
  response_codes = [200]
  headers        = local.proxmox_auth_headers

  request_parameters = {
    file = var.guest_host_key_path
  }

  skip_tls_verify = var.proxmox_insecure
  max_retry       = var.guest_agent_file_read_max_retries
  retry_interval  = var.guest_agent_file_read_retry_interval_seconds

  skip_destroy = true

  depends_on = [terracurl_request.wait_for_guest_agent]
}

resource "local_sensitive_file" "host_public_key" {
  filename = local.host_public_key_local_path
  content  = "${trimspace(jsondecode(terracurl_request.fetch_host_public_key.response).data.content)}\n"

  file_permission = "0644"

  depends_on = [terracurl_request.fetch_host_public_key]
}

# 5) OpenTofu signs the public key using a local ssh-keygen invocation.
# The CA private key stays local and is never uploaded by this example.
resource "null_resource" "sign_host_key" {
  triggers = {
    vm_id      = local.vm_instance_id
    principals = local.host_principals_csv
    validity   = var.host_certificate_validity
    cert_path  = var.guest_host_cert_path
    ca_pub     = sha256(trimspace(var.ssh_host_ca_public_key))
    host_pub   = sha256(local_sensitive_file.host_public_key.content)
  }

  depends_on = [local_sensitive_file.host_public_key]

  provisioner "local-exec" {
    command     = <<-EOT
      set -euo pipefail
      umask 077
      mkdir -p "${path.module}/.generated/${var.vm_name}"
      test -s "${local.host_public_key_local_path}"
      ssh-keygen \
        -s "${var.ssh_host_ca_private_key_path}" \
        -h \
        -I "${var.vm_name}" \
        -n "${local.host_principals_csv}" \
        -V "${var.host_certificate_validity}" \
        "${local.host_public_key_local_path}"
      # ssh-keygen writes <pubkey>-cert.pub; normalize to a stable name.
      mv -f "${path.module}/.generated/${var.vm_name}/ssh_host_ed25519_key-cert.pub" \
            "${local.host_cert_local_path}"
      ssh-keygen -L -f "${local.host_cert_local_path}" > \
        "${local.host_cert_meta_local_path}"
    EOT
    interpreter = ["/bin/bash", "-c"]
  }
}

# 6) OpenTofu publishes the certificate into the VM through the Guest Agent.
# POST /nodes/{node}/qemu/{vmid}/agent/file-write
# The endpoint accepts form fields including `file`, `content`, and optional `encode`.
# We upload the certificate file as multipart content.
resource "terracurl_request" "publish_host_certificate" {
  name           = "publish-host-certificate-${local.vm_instance_id}-${sha256(join("|", [local.host_principals_csv, var.host_certificate_validity, sha256(trimspace(var.ssh_host_ca_public_key)), local_sensitive_file.host_public_key.content]))}"
  url            = "${local.guest_agent_base}/file-write"
  method         = "POST"
  response_codes = [200]
  headers        = local.proxmox_auth_headers

  request_multipart = {
    parts = [
      {
        name  = "file"
        value = var.guest_host_cert_path
      },
      {
        name      = "content"
        file_path = local.host_cert_local_path
      },
      {
        name  = "encode"
        value = "0"
      },
    ]
  }

  skip_tls_verify = var.proxmox_insecure
  max_retry       = var.guest_agent_file_write_max_retries
  retry_interval  = var.guest_agent_file_write_retry_interval_seconds

  skip_destroy = true

  depends_on = [null_resource.sign_host_key]
}

# Optional: give cloud-init / the waiting script a nudge by touching a flag file.
# The cloud-init boot script also polls for the cert, so this is not strictly required.
resource "terracurl_request" "signal_cert_installed" {
  name           = "signal-cert-installed-${local.vm_instance_id}"
  url            = "${local.guest_agent_base}/file-write"
  method         = "POST"
  response_codes = [200]
  headers        = local.proxmox_auth_headers

  request_multipart = {
    parts = [
      {
        name  = "file"
        value = "/var/lib/ssh-host-cert/ready"
      },
      {
        name  = "content"
        value = local.cert_ready_flag
      },
      {
        name  = "encode"
        value = "0"
      },
    ]
  }

  skip_tls_verify = var.proxmox_insecure
  max_retry       = var.guest_agent_file_write_max_retries
  retry_interval  = var.guest_agent_file_write_retry_interval_seconds

  skip_destroy = true

  depends_on = [terracurl_request.publish_host_certificate]
}
