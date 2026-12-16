# Proxmox VM SSH host/user certificate example (OpenTofu)

Terraform/OpenTofu example that provisions a Debian VM on Proxmox, with user and host CAs.

This setup signs the VM-generated SSH host key with a host CA, and configures SSH user-certificate login with a user CA.

In this setup, the Proxmox hypervisor is root of trust, ensuring the VM's authenticity.

## Flow

TODO add machines involved in each step

1. OpenTofu creates a VM from a Debian cloud image.
2. Cloud-init generates the VM's SSH host keypair (private key stays on the VM).
2. Cloud-init publish the public host key via qemu guest-agent API.
3. OpenTofu reads the host public key through the Proxmox guest-agent API (`/agent/file-read`).
4. OpenTofu signs it locally with `ssh-keygen` using the host CA private key.
5. OpenTofu writes the signed host certificate back via `/agent/file-write`.
2. Cloud-init installs the user CA.
6. Cloud-init restart `sshd`:

TODO mermaid flow diagram

## Files

- `main.tf` – VM, guest-agent polling, key retrieval/signing/publishing
- `variables.tf` – inputs
- `outputs.tf` – outputs
- `versions.tf` – provider requirements
- `cloud-init/user-data.tftpl` – installs CAs/principals and defers sshd until the host certificate is present

## Usage

Create the CAs:
```bash
ssh-keygen -f ./ssh_host_ca -C "proxmox-vm-host-ca"
ssh-keygen -f ./ssh_user_ca -C "proxmox-vm-user-ca"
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

## Client setup

Trust the host CA (principals are controlled by `host_certificate_principals`):

```sshconfig
# ~/.ssh/known_hosts or a generated known_hosts fragment
@cert-authority *.example.internal ssh-ed25519 AAAAC3... proxmox-vm-host-ca
```

Sign a user key with the user CA (outside Terraform), including an allowed principal, then connect normally:

```bash
ssh-keygen -s ./ssh_user_ca -I alice -n debian -V +1d ~/.ssh/id_ed25519.pub
ssh debian@ssh-cert-demo.example.internal
```

The VM only needs the CA public keys. Adjust `ci_user_certificate_principals` if principals should differ from the Linux username. `guest_host_key_path` defaults to `/etc/ssh/ssh_host_ed25519_key.pub`; change it if your image uses a different path.
