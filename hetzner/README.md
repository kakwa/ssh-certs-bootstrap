# Hetzner SSH host/user certificates (OpenTofu)

Hetzner Cloud variant.

> [!NOTE]
> As it's impossible for the VM to publish data in Hetzner control plane, exchange uses an additional broker + uniq UUID + HMAC.
> See [`broker/`](../broker/) for the broker implementation.

## Usage

```bash
ssh-keygen -N '' -f ./ssh_host_ca -C "hetzner-vm-host-ca"
ssh-keygen -N '' -f ./ssh_user_ca -C "hetzner-vm-user-ca"

export TF_VAR_hcloud_token="your-hcloud-api-token"
export TF_VAR_ssh_host_ca_private_key_path="$PWD/ssh_host_ca"
export TF_VAR_ssh_host_ca_public_key="$(cat ./ssh_host_ca.pub)"
export TF_VAR_ssh_user_ca_public_key="$(cat ./ssh_user_ca.pub)"
# Whitelist your own IPv4 and IPv6 for SSH
export TF_VAR_ssh_ingress_cidr_blocks="[$(curl -4 -fsS ifconfig.io)/32,$(curl -6 -fsS ifconfig.io)/128]"

tofu init && tofu apply
```

Or copy `terraform.tfvars.example` to `terraform.tfvars`. First apply takes a few minutes (cloud-init + key publication).

## Connect

```bash
VM_IP=$(tofu output -raw server_ipv4_address)
ssh-keygen -N '' -f ./tmp_ssh_cert
ssh-keygen -s ./ssh_user_ca -I alice -n debian -V +15m ./tmp_ssh_cert
printf '@cert-authority %s %s\n' "$VM_IP" "$(cat ssh_host_ca.pub)" > known_hosts
ssh -o UserKnownHostsFile=./known_hosts -i ./tmp_ssh_cert debian@$VM_IP
```
