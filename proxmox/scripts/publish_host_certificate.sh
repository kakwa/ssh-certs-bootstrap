#!/bin/sh
set -eu

# publish_host_certificate.sh - publish the signed host certificate into the
# guest through the Proxmox qemu-guest-agent file-write API, then read it back
# and verify the sha256 digest before declaring success.
# Invoked by OpenTofu (null_resource.publish_host_certificate local-exec).
#
# Usage: publish_host_certificate.sh GUEST_CERT_PATH CERT_FILE AGENT_BASE MAX_RETRIES RETRY_INTERVAL
#
#   GUEST_CERT_PATH  destination path inside the guest
#   CERT_FILE        local signed certificate file
#   AGENT_BASE       guest-agent API base URL (…/qemu/<vmid>/agent)
#   MAX_RETRIES      number of write attempts
#   RETRY_INTERVAL   seconds between attempts
#
# The API token is read from the inherited TF_VAR_proxmox_api_token environment
# variable, so it never appears in argv or in state.

guest_cert_path=$1
cert_file=$2
agent_base=$3
max_retries=$4
retry_interval=$5

: "${TF_VAR_proxmox_api_token:?TF_VAR_proxmox_api_token is not set; load env.sh or export the variable first}"

test -s "$cert_file"
expected=$(sha256sum "$cert_file" | cut -d' ' -f1)

attempt=1
while [ "$attempt" -le "$max_retries" ]; do
  written=0
  if curl -sfk -X POST \
    -H "Authorization: PVEAPIToken=$TF_VAR_proxmox_api_token" \
    --data-urlencode "file=$guest_cert_path" \
    --data-urlencode "content@$cert_file" \
    "$agent_base/file-write"; then
    written=1
  fi
  if [ "$written" -eq 1 ]; then
    # Read the file back through the same API channel and verify it
    # byte-for-byte before declaring success.
    actual=$(curl -sfk -H "Authorization: PVEAPIToken=$TF_VAR_proxmox_api_token" \
      "$agent_base/file-read?file=$guest_cert_path" |
      python3 -c 'import json,sys,hashlib; print(hashlib.sha256(json.load(sys.stdin)["data"]["content"].encode()).hexdigest())' 2>/dev/null || true)
    if [ "$actual" = "$expected" ]; then
      echo "[publish-host-cert] certificate published and verified (sha256 $expected)"
      exit 0
    fi
    echo "[publish-host-cert] attempt $attempt/$max_retries: guest file sha256 '$actual' != expected '$expected'; retrying..." >&2
  else
    echo "[publish-host-cert] attempt $attempt/$max_retries failed; retrying in ${retry_interval}s..." >&2
  fi
  sleep "$retry_interval"
  attempt=$((attempt + 1))
done

echo "[publish-host-cert] giving up after $max_retries attempts" >&2
exit 1
