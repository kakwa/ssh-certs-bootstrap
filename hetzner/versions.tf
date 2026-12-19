terraform {
  required_version = ">= 1.6.0"

  required_providers {
    hcloud = {
      source  = "hetznercloud/hcloud"
      version = ">= 1.45.0"
    }
    time = {
      source  = "hashicorp/time"
      version = ">= 0.9.0"
    }
    # Generates the per-stack exchange UUID and the symmetric HMAC key shared
    # between OpenTofu and the guest (broker blobs are signed end to end).
    random = {
      source  = "hashicorp/random"
      version = ">= 3.5.0"
    }
    null = {
      source  = "hashicorp/null"
      version = ">= 3.2.0"
    }
  }
}
