# Proxmox VM SSH host/user certificate example (OpenTofu)

Terraform/OpenTofu example that provisions a Debian VM on Proxmox, with user and host CAs.

This setup signs the VM-generated SSH host key with a host CA, and configures SSH user-certificate login with a user CA.

In this setup, the Proxmox hypervisor is root of trust, ensuring the VM's authenticity.

## Flow

Machines involved: your workstation running OpenTofu, the Proxmox node, and the VM guest (cloud-init + qemu-guest-agent).

1. **OpenTofu → Proxmox**: creates the VM from a Debian cloud image and injects cloud-init user-data.
2. **VM guest (cloud-init)**: generates the SSH host keypair with `ssh-keygen -A` (private key stays on the VM), installs `qemu-guest-agent` and the user CA, and disables `sshd` until the signed host certificate is present.
3. **OpenTofu → Proxmox**: polls the guest-agent readiness endpoint (`/agent/info`) until the agent is up.
4. **OpenTofu → Proxmox**: reads the host public key through the guest-agent API (`/agent/file-read`).
5. **OpenTofu (local)**: signs the public key with `ssh-keygen` using the host CA private key (the CA key never leaves the workstation).
6. **OpenTofu → Proxmox**: writes the signed host certificate back via `/agent/file-write`.
7. **VM guest**: the cloud-init waiter script notices the certificate, validates it, enables/restarts `sshd`.

```mermaid
sequenceDiagram
    participant T as OpenTofu (workstation)
    participant P as Proxmox node
    participant V as VM guest (cloud-init + guest agent)

    T->>P: create VM from Debian cloud image
    P->>V: boot with cloud-init user-data
    V->>V: ssh-keygen -A (host keypair, private key stays in guest)
    V->>V: install user CA, disable sshd until cert is present
    T->>P: poll /agent/info (guest agent ready?)
    T->>P: GET /agent/file-read (host public key)
    P->>V: qemu-guest-agent reads the file
    P-->>T: host public key
    T->>T: ssh-keygen -s <host CA> (sign locally)
    T->>P: POST /agent/file-write (signed certificate)
    P->>V: qemu-guest-agent writes the certificate
    V->>V: validate cert, enable + restart sshd
```

## Files

- `main.tf` – VM, guest-agent polling, key retrieval/signing/publishing
- `variables.tf` – inputs
- `outputs.tf` – outputs
- `versions.tf` – provider requirements
- `terraform.tfvars.example` – example variable values
- `cloud-init/user-data.tftpl` – installs the CAs/principals and defers sshd until the signed host certificates are present
- `scripts/` – POSIX shell scripts invoked by the config, with arguments:
  - `sign_host_key.sh` – signs the guest host public key with the host CA (runs on the workstation)
  - `publish_host_certificate.sh` – uploads the signed certificate via the guest-agent API
  - `signal_cert_installed.sh` – writes a readiness flag via the guest-agent API
  - `wait_for_ssh_host_cert.sh` – embedded into cloud-init user-data; waits for the certificate in the guest, validates it, and enables sshd
- `known_hosts` – `@cert-authority` entry trusting host certificates signed by the host CA

Signed artifacts are written to `.generated/<vm_name>/` (host public key, certificate, and `ssh-keygen -L` inspection output); the directory is gitignored.

The `scripts/` are plain POSIX `/bin/sh` scripts called with explicit arguments; the API token is never passed as an argument — the scripts read it from the inherited `TF_VAR_proxmox_api_token` environment variable (exported by `env.sh`).

## Usage

Create the CAs:
```bash
ssh-keygen -N '' -f ./ssh_host_ca -C "proxmox-vm-host-ca"
ssh-keygen -N '' -f ./ssh_user_ca -C "proxmox-vm-user-ca"
```

Apply (replace env vars with your proxmox hypervisor & token):
```bash
export TF_VAR_proxmox_api_token="root@pam!tofu=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx"
export TF_VAR_proxmox_endpoint="https://proxmox.example:8006"
export TF_VAR_proxmox_node="pve1"

export TF_VAR_ssh_host_ca_private_key_path="$PWD/ssh_host_ca"
export TF_VAR_ssh_host_ca_public_key="$(cat ./ssh_host_ca.pub)"
export TF_VAR_ssh_user_ca_public_key="$(cat ./ssh_user_ca.pub)"

# Optional: principals allowed for the default cloud-init user (defaults to ci_user)
# export TF_VAR_ci_user_certificate_principals='["debian"]'

tofu init
tofu apply
```

Alternatively, copy `terraform.tfvars.example` to `terraform.tfvars` and edit it.

## Connecting

Get the VM's IP from the apply outputs:

```bash
tofu output -raw vm_ipv4_address_list
# e.g. [ "192.168.1.248" ]
```

Sign a user key with the user CA (client-side auth)
```bash
ssh-keygen -N '' -f ./tmp_ssh_cert -C "user-tmp-cert"
ssh-keygen -s ./ssh_user_ca -I alice -n debian -V +15m ./tmp_ssh_cert
```

Generate the `known_hosts` file with an `@cert-authority` entry that trusts
host certificates signed by the host CA:

```bash
VM_IP=192.168.1.248
printf '@cert-authority %s %s\n' "$VM_IP" "$(cat ssh_host_ca.pub)" > known_hosts
```

Connect to the instance, this should not prompt you for the usual accept key on first conn prompt:
```bash
ssh -o UserKnownHostsFile=./known_hosts \
    -i ./tmp_ssh_cert \
    debian@$VM_IP
```
