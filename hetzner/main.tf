locals {
  # Fixed demo settings (kept out of variables to minimize inputs).
  hcloud_location                       = "hel1"
  hcloud_server_type                    = "cpx12"
  debian_image_name                     = "debian-13"
  instance_name                         = "ssh-cert-demo"
  ci_user                               = "debian"
  vm_domain                             = "example.internal"
  guest_host_key_path                   = "/etc/ssh/ssh_host_ed25519_key.pub"
  guest_host_cert_path                  = "/etc/ssh/ssh_host_ed25519_key-cert.pub"
  guest_user_ca_path                    = "/etc/ssh/ssh_user_ca.pub"
  host_certificate_validity             = "-1h:+30m"
  cloud_init_wait_seconds               = 120
  fetch_host_key_max_retries            = 60
  fetch_host_key_retry_interval_seconds = 5

  # Host-certificate principals: the server name and its direct IPv4/IPv6.
  host_principals = distinct(concat(
    [hcloud_server.vm.name],
    compact([hcloud_server.vm.ipv4_address, hcloud_server.vm.ipv6_address]),
  ))
  host_principals_csv = join(",", local.host_principals)
  user_principals     = [local.ci_user]

  # External exchange broker (see ../broker): the guest publishes its host
  # public key and polls for the signed certificate there; OpenTofu reads the
  # key and uploads the certificate.
  broker_url = "https://ssh-cert-broker.kakwalab.ovh"

  # Local artifacts directories/files.
  generated_dir              = "${path.module}/.generated/${local.instance_name}/${hcloud_server.vm.id}"
  host_public_key_local_path = "${local.generated_dir}/ssh_host_ed25519_key.pub"
  host_cert_local_path       = "${local.generated_dir}/ssh_host_ed25519_key-cert.pub"
  host_cert_meta_local_path  = "${local.generated_dir}/ssh_host_key.cert.txt"
}

provider "hcloud" {
  token = var.hcloud_token
}

# Latest Debian system image for the configured architecture.
data "hcloud_image" "debian" {
  name              = local.debian_image_name
  with_architecture = "x86"
  most_recent       = true
}

# Short-lived shared broker id between OpenTofu and the guest
resource "random_uuid" "exchange" {}

# Symmetric key (256 bits of entropy) used by OpenTofu and the guest to HMAC
# the blobs exchanged through the broker.
resource "random_bytes" "exchange_hmac" {
  length = 32
}

# Firewall: default-deny inbound; SSH only from explicitly configured sources.
resource "hcloud_firewall" "ssh" {
  name = "${local.instance_name}-ssh"

  dynamic "rule" {
    for_each = length(var.ssh_ingress_cidr_blocks) > 0 ? [1] : []
    content {
      direction   = "in"
      protocol    = "tcp"
      port        = "22"
      source_ips  = var.ssh_ingress_cidr_blocks
      description = "SSH from configured workstation CIDRs"
    }
  }
}

# Create the server, with cloud-init script to handle pub key exchange
resource "hcloud_server" "vm" {
  name        = local.instance_name
  image       = data.hcloud_image.debian.id
  server_type = local.hcloud_server_type
  location    = local.hcloud_location

  firewall_ids = [hcloud_firewall.ssh.id]

  user_data = templatefile("${path.module}/cloud-init/user-data.tftpl", {
    instance_name               = local.instance_name
    fqdn                        = "${local.instance_name}.${local.vm_domain}"
    ci_user                     = local.ci_user
    ssh_authorized_keys         = []
    ca_public_key               = trimspace(var.ssh_host_ca_public_key)
    guest_host_key_path         = local.guest_host_key_path
    guest_host_key_path_no_pub  = trimsuffix(local.guest_host_key_path, ".pub")
    guest_host_cert_path        = local.guest_host_cert_path
    user_ca_public_key          = trimspace(var.ssh_user_ca_public_key)
    guest_user_ca_path          = local.guest_user_ca_path
    user_certificate_principals = local.user_principals
    broker_url                  = local.broker_url
    exchange_uuid               = random_uuid.exchange.id
    exchange_hmac_key           = random_bytes.exchange_hmac.base64
    hmac_envelope_script_b64    = base64encode(file("${path.module}/scripts/hmac-envelope.sh"))
  })

  labels = {
    managed-by = "opentofu-ssh-host-keys-example"
  }

  lifecycle {
    ignore_changes = [image]
  }
}

# Give cloud-init time to finish before reading the published public key.
resource "time_sleep" "wait_for_cloud_init" {
  depends_on      = [hcloud_server.vm]
  create_duration = "${local.cloud_init_wait_seconds}s"
}

# ---------------------------------------------------------------------------
# 2) Retrieve the host public key from the broker (retried until the guest
#    has published it).
# ---------------------------------------------------------------------------
resource "null_resource" "fetch_host_public_key" {
  triggers = {
    server_id     = hcloud_server.vm.id
    broker_url    = local.broker_url
    exchange_uuid = random_uuid.exchange.id
    hmac_key_sha  = sha256(random_bytes.exchange_hmac.base64)
  }

  depends_on = [time_sleep.wait_for_cloud_init]

  provisioner "local-exec" {
    command     = <<-EOT
      set -euo pipefail
      umask 077
      mkdir -p "${local.generated_dir}"

      out="${local.host_public_key_local_path}"
      envelope="${local.generated_dir}/unsigned.envelope"
      url="${local.broker_url}/${random_uuid.exchange.id}/unsigned"
      verifier="${path.module}/scripts/hmac-envelope.sh"
      for attempt in $(seq 1 ${local.fetch_host_key_max_retries}); do
        # -f makes curl fail on 404/429/5xx; verify also rejects tampered blobs.
        if curl -fsS --max-time 15 -o "$${envelope}" "$${url}" 2>/dev/null \
            && [ -s "$${envelope}" ] \
            && "$${verifier}" verify "$${envelope}" "$${out}"; then
          echo "[fetch-host-key] retrieved and HMAC-verified host public key from broker"
          exit 0
        fi
        echo "[fetch-host-key] attempt $${attempt}/${local.fetch_host_key_max_retries}: not published/verified yet; retrying in ${local.fetch_host_key_retry_interval_seconds}s..." >&2
        sleep ${local.fetch_host_key_retry_interval_seconds}
      done
      echo "[fetch-host-key] giving up after ${local.fetch_host_key_max_retries} attempts" >&2
      exit 1
    EOT
    interpreter = ["/bin/bash", "-c"]
    environment = {
      HMAC_KEY = random_bytes.exchange_hmac.base64
    }
  }
}

# ---------------------------------------------------------------------------
# 3) Sign the public key locally with ssh-keygen.
# ---------------------------------------------------------------------------
resource "null_resource" "sign_host_key" {
  triggers = {
    server_id  = hcloud_server.vm.id
    principals = local.host_principals_csv
    validity   = local.host_certificate_validity
    cert_path  = local.guest_host_cert_path
    ca_pub     = sha256(trimspace(var.ssh_host_ca_public_key))
    # try(): the key file may not exist yet at plan time (first apply) or may
    # have been removed (e.g. before a destroy); the provisioner re-creates it.
    host_pub   = try(sha256(file(local.host_public_key_local_path)), "")
  }

  depends_on = [null_resource.fetch_host_public_key]

  provisioner "local-exec" {
    command     = <<-EOT
      set -euo pipefail
      umask 077
      mkdir -p "${local.generated_dir}"
      test -s "${local.host_public_key_local_path}"
      ssh-keygen \
        -s "${var.ssh_host_ca_private_key_path}" \
        -h \
        -I "${local.instance_name}" \
        -n "${local.host_principals_csv}" \
        -V "${local.host_certificate_validity}" \
        "${local.host_public_key_local_path}"
      # ssh-keygen writes <pubkey>-cert.pub, which already matches the stable
      # host_cert_local_path; no rename needed.
      ssh-keygen -L -f "${local.host_cert_local_path}" > \
        "${local.host_cert_meta_local_path}"
    EOT
    interpreter = ["/bin/bash", "-c"]
  }
}

# ---------------------------------------------------------------------------
# 4) Publish the signed certificate to the broker.
#    The guest's waiter script grabs it and enables sshd.
# ---------------------------------------------------------------------------
resource "null_resource" "publish_host_certificate" {
  triggers = {
    server_id     = hcloud_server.vm.id
    broker_url    = local.broker_url
    exchange_uuid = random_uuid.exchange.id
    hmac_key_sha  = sha256(random_bytes.exchange_hmac.base64)
    # try(): see note in null_resource.sign_host_key; the cert may not exist
    # at plan time (first apply) or may have been removed (e.g. before destroy).
    cert_sha      = try(sha256(file(local.host_cert_local_path)), "")
  }

  depends_on = [null_resource.sign_host_key]

  provisioner "local-exec" {
    command     = <<-EOT
      set -euo pipefail
      umask 077
      mkdir -p "${local.generated_dir}"

      url="${local.broker_url}/${random_uuid.exchange.id}/signed"
      envelope="${local.generated_dir}/signed.envelope"
      signer="${path.module}/scripts/hmac-envelope.sh"
      "$${signer}" sign "${local.host_cert_local_path}" > "$${envelope}"
      for attempt in 1 2 3; do
        if curl -fsS --max-time 15 -X PUT --data-binary @"$${envelope}" "$${url}"; then
          echo "[publish-cert] HMAC-signed certificate published to broker"
          exit 0
        fi
        echo "[publish-cert] attempt $${attempt}/3 failed; retrying in 5s..." >&2
        sleep 5
      done
      echo "[publish-cert] giving up publishing the signed certificate" >&2
      exit 1
    EOT
    interpreter = ["/bin/bash", "-c"]
    environment = {
      HMAC_KEY = random_bytes.exchange_hmac.base64
    }
  }
}
