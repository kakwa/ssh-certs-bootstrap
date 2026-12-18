locals {
  # Default principals: VM name, FQDN, and the IPv4 address(es) the guest
  # actually reported after cloud-init (DHCP or static), so clients can connect
  # by IP and still verify the host certificate without extra configuration.
  host_principals = length(var.host_certificate_principals) > 0 ? var.host_certificate_principals : concat(
    [
      var.vm_name,
      "${var.vm_name}.${var.vm_domain}",
    ],
    flatten(values(proxmox_cloudinit_bootstrap.vm.ipv4_addresses)),
  )

  host_principals_csv = join(",", local.host_principals)

  user_principals = length(var.ci_user_certificate_principals) > 0 ? var.ci_user_certificate_principals : [var.ci_user]

  # Used to force re-signing/publishing when the VM is recreated.
  vm_instance_id = proxmox_virtual_environment_vm.vm.id

  proxmox_api_base = "${trimsuffix(var.proxmox_endpoint, "/")}/api2/json"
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
  username  = "infra@pve"
  api_token = var.proxmox_api_token
  insecure  = var.proxmox_insecure
}

provider "terracurl" {
  # Per-request TLS settings are used below so this works with self-signed PVE.
}

# Debian cloud image, downloaded on the PVE node to `local` (dir storage).
# The VM imports its boot disk from this file into the target VM datastore.
resource "proxmox_download_file" "debian" {
  node_name    = var.proxmox_node
  datastore_id = var.image_datastore
  content_type = "import"
  file_name    = var.debian_image_filename
  url          = var.debian_image_url
}

# Render cloud-init user-data. The guest generates its own host key and waits
# for the signed host certificate before enabling sshd.
locals {
  cloud_init_user_data = templatefile("${path.module}/cloud-init/user-data.tftpl", {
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

  # NoCloud network-config for the seed ISO: match the single NIC by MAC so the
  # guest-side interface name (predictable names) does not matter.
  # Netplan v2 format (cloud-init's netplan renderer passes it through): the
  # top-level `network:` key and `version: 2` are required; MAC matching uses
  # `match: { macaddress: ... }` (lowercase, quoted).
  nic_mac = lower(proxmox_virtual_environment_vm.vm.network_device[0].mac_address)

  cloud_init_network_config = var.ci_ipv4_address == "dhcp" ? yamlencode({
    network = {
      version = 2
      ethernets = {
        nic0 = {
          match = {
            macaddress = local.nic_mac
          }
          dhcp4 = true
        }
      }
    }
    }) : yamlencode({
    network = {
      version = 2
      ethernets = {
        nic0 = {
          match = {
            macaddress = local.nic_mac
          }
          addresses = [var.ci_ipv4_address]
          routes = [
            { to = "default", via = var.ci_ipv4_gateway },
          ]
        }
      }
    }
  })
}

# 1) OpenTofu creates the VM: Proxmox imports the Debian cloud image disk.
# The VM is created stopped; proxmox_cloudinit_bootstrap below starts it once
# the NoCloud seed ISO is attached (no SSH to the hypervisor is required).
resource "proxmox_virtual_environment_vm" "vm" {
  name      = var.vm_name
  node_name = var.proxmox_node
  vm_id     = var.vm_id

  # The bootstrap resource starts the VM; ignore later drift so it is not
  # stopped again on the next apply.
  started = false

  # qemu-guest-agent must be present in the image/template for agent file-read/write.
  # Debian cloud images do not always include it by default; see cloud-init runcmd below.
  agent {
    enabled = true

    # Do not block on agent networking; cloud-init is still configuring the guest.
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
    import_from  = proxmox_download_file.debian.id
  }

  network_device {
    bridge = var.vm_network_bridge
  }

  # Empty CD-ROM the bootstrap attaches its temporary NoCloud seed ISO to.
  cdrom {
    interface = "ide0"
    file_id   = "none"
  }

  lifecycle {
    ignore_changes = [started]
  }
}

# 2) Bootstrap the stopped VM with cloud-init via a temporary NoCloud seed ISO
# uploaded through the Proxmox API (no SSH needed). The resource starts the VM,
# waits for cloud-init to finish (reading /run/cloud-init/result.json through
# the guest agent), then ejects and deletes the seed ISO.
resource "proxmox_cloudinit_bootstrap" "vm" {
  vm_id        = proxmox_virtual_environment_vm.vm.vm_id
  datastore_id = var.image_datastore

  user_data      = local.cloud_init_user_data
  network_config = local.cloud_init_network_config

  lifecycle {
    # Bootstrap a replaced VM again (cloud-init applies the seed on first boot only).
    replace_triggered_by = [proxmox_virtual_environment_vm.vm.id]

    precondition {
      condition     = var.ci_ipv4_address == "dhcp" || var.ci_ipv4_gateway != null
      error_message = "ci_ipv4_gateway must be set when ci_ipv4_address is a static address."
    }
  }
}

# 3) Wait for the QEMU Guest Agent to be ready (trusted management channel).
# The bootstrap resource already waited for cloud-init to finish; this is a
# cheap safety net before the agent file operations below.
# Uses Proxmox API: GET /nodes/{node}/qemu/{vmid}/agent/info
resource "terracurl_request" "wait_for_guest_agent" {
  name               = "wait-for-guest-agent-${local.vm_instance_id}"
  url                = "${local.guest_agent_base}/info"
  method             = "GET"
  response_codes     = [200]
  headers_wo         = local.proxmox_auth_headers
  headers_wo_version = 1

  skip_tls_verify = var.proxmox_insecure
  max_retry       = var.guest_agent_ready_max_retries
  retry_interval  = var.guest_agent_ready_retry_interval_seconds

  # No remote side-effect to clean up.
  skip_destroy = true

  depends_on = [proxmox_cloudinit_bootstrap.vm]
}

# 4) Guest publishes its public key; OpenTofu retrieves it through the
# Proxmox REST API (qemu guest agent file-read).
# GET /nodes/{node}/qemu/{vmid}/agent/file-read?file=...
resource "terracurl_request" "fetch_host_public_key" {
  name               = "fetch-host-public-key-${local.vm_instance_id}"
  url                = "${local.guest_agent_base}/file-read"
  method             = "GET"
  response_codes     = [200]
  headers_wo         = local.proxmox_auth_headers
  headers_wo_version = 1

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
# The endpoint only accepts application/x-www-form-urlencoded bodies (it rejects
# multipart uploads). IMPORTANT: this PVE version does NOT honor `encode=1` —
# the payload is written to the guest verbatim — so the certificate is sent
# raw (urlencoded) and the write is verified by reading the file back and
# comparing sha256 digests. (file-read likewise returns raw content, not base64.)
# The certificate file only exists after sign_host_key ran (i.e. at apply time),
# so this cannot be a terracurl_request (its request body is fixed at plan time);
# we use local-exec + curl instead. The API token is read from the inherited
# TF_VAR_proxmox_api_token environment variable, so it never appears in the
# command text or in state.
resource "null_resource" "publish_host_certificate" {
  triggers = {
    vm_id      = local.vm_instance_id
    principals = local.host_principals_csv
    validity   = var.host_certificate_validity
    cert_path  = var.guest_host_cert_path
    ca_pub     = sha256(trimspace(var.ssh_host_ca_public_key))
    host_pub   = sha256(local_sensitive_file.host_public_key.content)
  }

  depends_on = [null_resource.sign_host_key]

  provisioner "local-exec" {
    command     = <<-EOT
      set -euo pipefail
      : "$${TF_VAR_proxmox_api_token:?"TF_VAR_proxmox_api_token is not set (source env.sh first)"}"
      cert="${local.host_cert_local_path}"
      test -s "$${cert}"
      expected="$(sha256sum "$${cert}" | cut -d' ' -f1)"
      for attempt in $(seq 1 ${var.guest_agent_file_write_max_retries}); do
        written=0
        if curl -sfk -X POST \
            -H "Authorization: PVEAPIToken=$${TF_VAR_proxmox_api_token}" \
            --data-urlencode "file=${var.guest_host_cert_path}" \
            --data-urlencode "content@$${cert}" \
            "${local.guest_agent_base}/file-write"; then
          written=1
        fi
        if [[ "$${written}" -eq 1 ]]; then
          # Read the file back through the same API channel and verify it
          # byte-for-byte before declaring success.
          actual="$(curl -sfk -H "Authorization: PVEAPIToken=$${TF_VAR_proxmox_api_token}" \
            "${local.guest_agent_base}/file-read?file=${var.guest_host_cert_path}" | \
            python3 -c 'import json,sys,hashlib; print(hashlib.sha256(json.load(sys.stdin)["data"]["content"].encode()).hexdigest())' 2>/dev/null || true)"
          if [[ "$${actual}" == "$${expected}" ]]; then
            echo "[publish-host-cert] certificate published and verified (sha256 $${expected})"
            exit 0
          fi
          echo "[publish-host-cert] attempt $${attempt}/${var.guest_agent_file_write_max_retries}: guest file sha256 '$${actual}' != expected '$${expected}'; retrying..." >&2
        else
          echo "[publish-host-cert] attempt $${attempt}/${var.guest_agent_file_write_max_retries} failed; retrying in ${var.guest_agent_file_write_retry_interval_seconds}s..." >&2
        fi
        sleep ${var.guest_agent_file_write_retry_interval_seconds}
      done
      echo "[publish-host-cert] giving up after ${var.guest_agent_file_write_max_retries} attempts" >&2
      exit 1
    EOT
    interpreter = ["/bin/bash", "-c"]
  }
}

# Optional: give cloud-init / the waiting script a nudge by touching a flag file.
# The cloud-init boot script also polls for the cert and writes this flag itself,
# so this is not strictly required — but writing it here makes the apply result
# self-contained. Raw urlencoded content, same as publish_host_certificate
# (this PVE version writes file-write payloads verbatim; `encode=1` is ignored).
resource "null_resource" "signal_cert_installed" {
  triggers = {
    vm_id = local.vm_instance_id
  }

  depends_on = [null_resource.publish_host_certificate]

  provisioner "local-exec" {
    command     = <<-EOT
      set -euo pipefail
      : "$${TF_VAR_proxmox_api_token:?"TF_VAR_proxmox_api_token is not set (source env.sh first)"}"
      for attempt in $(seq 1 ${var.guest_agent_file_write_max_retries}); do
        if curl -sfk -X POST \
            -H "Authorization: PVEAPIToken=$${TF_VAR_proxmox_api_token}" \
            --data-urlencode "file=/var/lib/ssh-host-cert/ready" \
            --data-urlencode "content=${local.cert_ready_flag}" \
            "${local.guest_agent_base}/file-write"; then
          exit 0
        fi
        echo "[signal-cert] attempt $${attempt}/${var.guest_agent_file_write_max_retries} failed; retrying in ${var.guest_agent_file_write_retry_interval_seconds}s..." >&2
        sleep ${var.guest_agent_file_write_retry_interval_seconds}
      done
      echo "[signal-cert] giving up after ${var.guest_agent_file_write_max_retries} attempts" >&2
      exit 1
    EOT
    interpreter = ["/bin/bash", "-c"]
  }
}
