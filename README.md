# ssh-certs-bootstrap

OpenTofu examples for bootstrapping SSH trust on freshly provisioned VMs with
SSH certificates - replacing `known_hosts` pinning and `authorized_keys`
management.

- [`proxmox/`](proxmox/) — Proxmox VE (exchange via qemu-guest-agent API)
- [`aws/`](aws/) — AWS EC2 (exchange via SSM Parameter Store, **untested**)
- [`hetzner/`](hetzner/) — Hetzner Cloud (exchange via external [`broker/`](broker/), with end-to-end HMAC)

## Setup principles

- **Infra provider = root of trust for provisioning**: cloud-init user-data
  injection is a trusted channel for CA keys, sshd config, and bootstrap
  scripts.
- **Host CA = root of trust for host authenticity**: the guest generates its
  host keypair; OpenTofu signs it with the host CA. Clients trust any
  certificate signed by that CA via a single `@cert-authority` entry.
- **Private keys never leave their machine**: host private key stays in the
  guest, CA private keys stay on the workstation.
- **No unauthenticated window**: `sshd` stays disabled until a valid signed
  host certificate is installed.

## Flow

1. OpenTofu creates the VM and injects cloud-init user-data.
2. Guest generates its host keypair, installs the user CA, keeps `sshd`
   disabled until the certificate arrives.
3. OpenTofu fetches the host public key through the provider's channel.
4. OpenTofu signs it locally with the host CA.
5. OpenTofu writes the signed certificate back through the same channel.
6. Guest validates the certificate and enables `sshd`.

```mermaid
sequenceDiagram
    participant T as OpenTofu (workstation)
    participant I as Infra provider
    participant V as VM guest (cloud-init)

    T->>I: create VM (cloud-init user-data injected)
    I->>V: boot
    V->>V: generate host keypair, install user CA, sshd disabled
    T->>I: fetch host public key
    I-->>T: host public key
    T->>T: ssh-keygen -s <host CA> (sign locally)
    T->>I: upload signed host certificate
    I->>V: certificate delivered
    V->>V: validate cert, enable sshd
```

See each example's README for provider-specific details.
