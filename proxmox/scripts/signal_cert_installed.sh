#!/bin/sh
set -eu

# signal_cert_installed.sh - write the ready-flag file into the guest through
# the qemu-guest-agent file-write API (with retries).
# Invoked by OpenTofu (null_resource.signal_cert_installed local-exec).
#
# Usage: signal_cert_installed.sh AGENT_BASE FLAG_PATH FLAG_CONTENT MAX_RETRIES RETRY_INTERVAL
#
#   AGENT_BASE     guest-agent API base URL (…/qemu/<vmid>/agent)
#   FLAG_PATH      guest path of the ready flag
#   FLAG_CONTENT   content written to the flag (may contain newlines)
#   MAX_RETRIES    number of write attempts
#   RETRY_INTERVAL seconds between attempts
#
# The API token is read from the inherited TF_VAR_proxmox_api_token environment
# variable, so it never appears in argv or in state.

agent_base=$1
flag_path=$2
flag_content=$3
max_retries=$4
retry_interval=$5

: "${TF_VAR_proxmox_api_token:?TF_VAR_proxmox_api_token is not set; load env.sh or export the variable first}"

attempt=1
while [ "$attempt" -le "$max_retries" ]; do
  if curl -sfk -X POST \
    -H "Authorization: PVEAPIToken=$TF_VAR_proxmox_api_token" \
    --data-urlencode "file=$flag_path" \
    --data-urlencode "content=$flag_content" \
    "$agent_base/file-write"; then
    exit 0
  fi
  echo "[signal-cert] attempt $attempt/$max_retries failed; retrying in ${retry_interval}s..." >&2
  sleep "$retry_interval"
  attempt=$((attempt + 1))
done

echo "[signal-cert] giving up after $max_retries attempts" >&2
exit 1
