locals {
  name   = "ssh-cert-demo"
  region = "eu-central-1"

  ci_user             = "debian"
  host_key_path       = "/etc/ssh/ssh_host_ed25519_key.pub"
  host_key_path_nopub = trimsuffix(local.host_key_path, ".pub")
  host_cert_path      = "/etc/ssh/ssh_host_ed25519_key-cert.pub"
  user_ca_path        = "/etc/ssh/ssh_user_ca.pub"
  host_cert_validity  = "-1h:+30m"
  host_principals_csv = join(",", distinct(concat(compact([aws_instance.vm.private_ip, aws_instance.vm.public_ip]), aws_instance.vm.ipv6_addresses)))

  ssm_param_prefix  = "/${local.name}"
  ssm_pub_key_param = "${local.ssm_param_prefix}/${aws_instance.vm.id}/host_public_key"
  ssm_cert_param    = "${local.ssm_param_prefix}/${aws_instance.vm.id}/host_certificate"

  generated_dir              = "${path.module}/.generated/${local.name}/${aws_instance.vm.id}"
  host_public_key_local_path = "${local.generated_dir}/ssh_host_ed25519_key.pub"
  host_cert_local_path       = "${local.generated_dir}/ssh_host_ed25519_key.cert.pub"
  host_cert_meta_local_path  = "${local.generated_dir}/ssh_host_key.cert.txt"
}

provider "aws" {
  region = local.region
}

data "aws_ami" "debian" {
  most_recent = true
  owners      = ["136693071363"]

  filter {
    name   = "name"
    values = ["debian-13-amd64-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

data "aws_caller_identity" "current" {}

resource "aws_iam_role" "instance" {
  name = "${local.name}-instance-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "ec2.amazonaws.com"
        }
      }
    ]
  })

  tags = { Name = "${local.name}-instance-role" }
}

resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.instance.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "ssm_param_exchange" {
  name = "${local.name}-ssm-param-exchange"
  role = aws_iam_role.instance.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "SsmParamExchange"
        Effect   = "Allow"
        Action   = ["ssm:PutParameter", "ssm:GetParameter", "ssm:GetParameters"]
        Resource = "arn:aws:ssm:${local.region}:${data.aws_caller_identity.current.account_id}:parameter/${local.name}/*"
      }
    ]
  })
}

resource "aws_iam_instance_profile" "instance" {
  name = "${local.name}-instance-profile"
  role = aws_iam_role.instance.name
}

resource "aws_instance" "vm" {
  ami                         = data.aws_ami.debian.id
  instance_type               = "t3.micro"
  subnet_id                   = aws_subnet.public.id
  vpc_security_group_ids      = [aws_security_group.this.id]
  iam_instance_profile        = aws_iam_instance_profile.instance.name
  associate_public_ip_address = true
  ipv6_address_count          = 1

  user_data = templatefile("${path.module}/cloud-init/user-data.tftpl", {
    instance_name               = local.name
    fqdn                        = "${local.name}.example.internal"
    ci_user                     = local.ci_user
    ssh_authorized_keys         = []
    ca_public_key               = trimspace(var.ssh_host_ca_public_key)
    guest_host_key_path         = local.host_key_path
    guest_host_key_path_no_pub  = local.host_key_path_nopub
    guest_host_cert_path        = local.host_cert_path
    user_ca_public_key          = trimspace(var.ssh_user_ca_public_key)
    guest_user_ca_path          = local.user_ca_path
    user_certificate_principals = [local.ci_user]
    aws_region                  = local.region
    ssm_param_prefix            = local.ssm_param_prefix
  })

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  root_block_device {
    volume_size = 20
    volume_type = "gp3"
  }

  tags = { Name = local.name }

  lifecycle {
    ignore_changes = [ami]
  }
}

resource "time_sleep" "wait_for_cloud_init" {
  depends_on      = [aws_instance.vm]
  create_duration = "120s"
}

resource "null_resource" "fetch_host_public_key" {
  triggers = {
    instance_id = aws_instance.vm.id
    param       = local.ssm_pub_key_param
  }

  depends_on = [time_sleep.wait_for_cloud_init]

  provisioner "local-exec" {
    command     = <<-EOT
      set -euo pipefail
      umask 077
      mkdir -p "${local.generated_dir}"
      out="${local.host_public_key_local_path}"
      for attempt in $(seq 1 60); do
        if aws ssm get-parameter \
            --region "${local.region}" \
            --name "${local.ssm_pub_key_param}" \
            --query "Parameter.Value" --output text > "$${out}" 2>/dev/null; then
          if [ -s "$${out}" ]; then
            echo "[fetch-host-key] retrieved host public key"
            exit 0
          fi
        fi
        echo "[fetch-host-key] attempt $${attempt}/60: parameter not ready yet; retrying in 5s..." >&2
        sleep 5
      done
      echo "[fetch-host-key] giving up after 60 attempts" >&2
      exit 1
    EOT
    interpreter = ["/bin/bash", "-c"]
  }
}

resource "null_resource" "sign_host_key" {
  triggers = {
    instance_id = aws_instance.vm.id
    principals  = local.host_principals_csv
    validity    = local.host_cert_validity
    ca_pub      = sha256(trimspace(var.ssh_host_ca_public_key))
    host_pub    = sha256(file(local.host_public_key_local_path))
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
        -I "${local.name}" \
        -n "${local.host_principals_csv}" \
        -V "${local.host_cert_validity}" \
        "${local.host_public_key_local_path}"
      mv -f "${local.generated_dir}/ssh_host_ed25519_key-cert.pub" \
            "${local.host_cert_local_path}"
      ssh-keygen -L -f "${local.host_cert_local_path}" > \
        "${local.host_cert_meta_local_path}"
    EOT
    interpreter = ["/bin/bash", "-c"]
  }
}

resource "aws_ssm_parameter" "host_certificate" {
  name  = local.ssm_cert_param
  type  = "String"
  value = file(local.host_cert_local_path)

  depends_on = [null_resource.sign_host_key]
}

resource "null_resource" "cleanup_public_key_param" {
  triggers = {
    param  = local.ssm_pub_key_param
    region = local.region
  }

  provisioner "local-exec" {
    when    = destroy
    command = "aws ssm delete-parameter --region \"${self.triggers.region}\" --name \"${self.triggers.param}\" || true"
  }
}
