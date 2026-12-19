# AWS EC2 SSH host/user certificate example (OpenTofu)

> [!WARNING]
> **Untested.** Not validated end-to-end; may need adjustments for your AWS account, region, or AMI.

Provisions a Debian EC2 instance on AWS and wires SSH host/user certificates, using SSM Parameter Store as the key-exchange channel. The host CA private key stays on your workstation; no SSH access is needed during provisioning.

All values are hardcoded in `main.tf`/`network.tf` (region `eu-central-1`, `t3.micro` `ssh-cert-demo`, Debian 13 AMI `136693071363`, VPC `10.99.0.0/16`, subnet `10.99.1.0/24`, user `debian`, cert validity `-1h:+30m`). Only the CA keys are inputs. Edit those files to change anything. SSH ingress is **not** opened by default.

## Usage

```bash
# 1. Create the CAs (keep private keys local)
ssh-keygen -N '' -f ./ssh_host_ca -C "aws-vm-host-ca"
ssh-keygen -N '' -f ./ssh_user_ca -C "aws-vm-user-ca"

# 2. Set the CA inputs
cp terraform.tfvars.example terraform.tfvars   # edit with your CA key path + public key contents

# 3. Apply (first run waits a few minutes for cloud-init to publish the host key to SSM)
tofu init
tofu apply
```

Flow: OpenTofu creates the instance → cloud-init generates the host key and publishes it to SSM → OpenTofu reads it, signs it locally with the host CA, and publishes the certificate to SSM → the instance validates the cert and enables `sshd`.

## Connecting

Add an ingress rule for your IP in `network.tf` (port 22 is closed by default), then:

```bash
VM_IP="$(tofu output -raw instance_public_ip)"

ssh-keygen -N '' -f ./tmp_ssh_cert -C "user-tmp-cert"
ssh-keygen -s ./ssh_user_ca -I alice -n debian -V +15m ./tmp_ssh_cert

printf '@cert-authority %s %s\n' "$VM_IP" "$(cat ssh_host_ca.pub)" > known_hosts

ssh -o UserKnownHostsFile=./known_hosts -i ./tmp_ssh_cert debian@$VM_IP
```

Prereqs: AWS credentials with EC2/VPC/IAM/SSM permissions, AWS CLI v2, `ssh-keygen`, OpenTofu/Terraform.
