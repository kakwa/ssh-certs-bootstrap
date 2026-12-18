#!/bin/sh
set -eu

# wait_for_ssh_host_cert.sh - guest-side helper that waits for OpenTofu to
# install the signed SSH host certificate (via qemu-guest-agent), validates it,
# and only then enables sshd. Installed into the guest by cloud-init from this
# file and invoked with arguments from the cloud-init runcmd:
#
# Usage: wait_for_ssh_host_cert.sh CERT_PATH HOST_KEY_PUB_PATH READY_FLAG
#
#   CERT_PATH        guest path of the signed host certificate
#   HOST_KEY_PUB_PATH guest host public key to cross-check the cert against
#   READY_FLAG       guest path marking readiness once sshd is configured

# The script runs detached via nohup from a cloud-init runcmd; make sure the
# standard tool locations are on PATH regardless of the inherited env.
PATH="/usr/sbin:/usr/bin:/sbin:/bin:$PATH"
export PATH

cert_path=$1
host_key_pub=$2
ready_flag=$3

echo "[ssh-host-cert] waiting for signed host certificate at $cert_path..."
# Wait until OpenTofu has published the signed certificate via qemu-guest-agent.
while [ ! -s "$cert_path" ]; do
  sleep 2
done

# Basic validation: ensure the certificate is a valid SSH certificate.
# Retry a few times: the publisher (qemu-guest-agent file-write) may be
# mid-write when the file first appears, so a single read can be partial.
valid=0
attempt=1
while [ "$attempt" -le 15 ]; do
  # Do NOT redirect stderr: the script's output is captured in
  # /var/log/ssh-host-cert-wait.log, so validation errors (and the cert
  # details on success) stay diagnosable instead of failing silently.
  if ssh-keygen -L -f "$cert_path" 2>&1; then
    valid=1
    break
  fi
  echo "[ssh-host-cert] certificate not valid yet, retry $attempt/15..."
  sleep 2
  attempt=$((attempt + 1))
done
if [ "$valid" -ne 1 ]; then
  echo "[ssh-host-cert] certificate file exists but is not a valid SSH certificate" >&2
  exit 1
fi

# If the host public key is available, ensure the cert matches it.
if [ -s "$host_key_pub" ]; then
  cert_pub=$(ssh-keygen -y -f "$cert_path" 2>/dev/null || true)
  host_pub=$(cut -d' ' -f1,2 "$host_key_pub" 2>/dev/null || true)
  if [ -n "$cert_pub" ] && [ -n "$host_pub" ] && [ "$cert_pub" != "$host_pub" ]; then
    echo "[ssh-host-cert] certificate does not match host public key $host_key_pub" >&2
    exit 1
  fi
fi

chmod 0644 "$cert_path"
chown root:root "$cert_path"

# OpenSSH >= 9.8 `sshd -t` requires the privilege separation directory to
# exist, and on this image nothing creates /run/sshd before the unit
# starts (systemd's RuntimeDirectory=sshd only applies at unit start).
# Create it idempotently so the config check below can run.
install -d -m 0755 -o root -g root /run/sshd

# Validate sshd config before enabling the service.
sshd -t

# Mark readiness (useful for debugging / optional signaling).
mkdir -p "$(dirname "$ready_flag")"
echo "ready" >"$ready_flag"

echo "[ssh-host-cert] certificate installed and sshd config validated; enabling sshd"
systemctl enable --now ssh
systemctl restart ssh || systemctl restart sshd
