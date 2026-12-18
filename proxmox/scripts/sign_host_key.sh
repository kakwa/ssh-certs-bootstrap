#!/bin/sh
set -eu
umask 077

# sign_host_key.sh - sign a guest SSH host public key with the host CA.
# Invoked by OpenTofu (null_resource.sign_host_key local-exec).
#
# Usage: sign_host_key.sh CA_PRIVATE_KEY IDENTITY PRINCIPALS_CSV VALIDITY PUB_KEY CERT_OUT META_OUT
#
#   CA_PRIVATE_KEY  path to the host CA private key (stays on the workstation)
#   IDENTITY        certificate identifier (-I), e.g. the VM name
#   PRINCIPALS_CSV  comma-separated list of principals (-n)
#   VALIDITY        ssh-keygen validity interval, e.g. -1h:+30m
#   PUB_KEY         guest host public key downloaded to the workstation
#   CERT_OUT        stable output path for the signed certificate
#   META_OUT        output path for the `ssh-keygen -L` inspection text

ca_key=$1
identity=$2
principals=$3
validity=$4
pub_key=$5
cert_out=$6
meta_out=$7

mkdir -p "$(dirname "$pub_key")"
test -s "$pub_key"

ssh-keygen \
  -s "$ca_key" \
  -h \
  -I "$identity" \
  -n "$principals" \
  -V "$validity" \
  "$pub_key"

# ssh-keygen writes <pubkey>-cert.pub next to the input; normalize to the
# stable output name.
generated_cert="$(dirname "$pub_key")/$(basename "$pub_key" .pub)-cert.pub"
mv -f "$generated_cert" "$cert_out"

ssh-keygen -L -f "$cert_out" >"$meta_out"
