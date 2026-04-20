terraform {
  required_providers {
    coder = {
      source = "coder/coder"
    }
    libvirt = {
      source  = "dmacvicar/libvirt"
      version = "~> 0.9"
    }
    ansible = {
      source  = "ansible/ansible"
      version = "~> 1.3"
    }
    external = {
      source  = "hashicorp/external"
      version = "~> 2.3"
    }
  }
}

provider "coder" {}

provider "libvirt" {
  uri = "qemu:///system"
}

data "coder_workspace" "me" {}
data "coder_workspace_owner" "me" {}

locals {
  vm_name  = "coder-${lower(data.coder_workspace_owner.me.name)}-${lower(data.coder_workspace.me.name)}"
  username = data.coder_workspace_owner.me.name
}

resource "coder_agent" "main" {
  arch = "amd64"
  os   = "linux"
  dir  = "/home/${local.username}"

  metadata {
    display_name = "CPU Usage"
    key          = "cpu_usage"
    script       = "top -bn1 | awk '/Cpu/ {printf \"%.1f%%\", 100 - $8}'"
    interval     = 10
    timeout      = 5
  }

  metadata {
    display_name = "RAM Usage"
    key          = "ram_usage"
    script       = "free -h | awk '/^Mem/ {printf \"%s / %s\", $3, $2}'"
    interval     = 10
    timeout      = 5
  }

  metadata {
    display_name = "Disk Usage"
    key          = "disk_usage"
    script       = "df -h / | awk 'NR==2 {printf \"%s / %s (%s)\", $3, $2, $5}'"
    interval     = 60
    timeout      = 5
  }
}


resource "libvirt_volume" "base" {
  name = "ubuntu-24.04-base.qcow2"
  pool = "default"
  target = {
    format = {
      type = "qcow2"
    }
  }
  create = {
    content = {
      url = "https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img"
    }
  }
}

resource "libvirt_volume" "workspace" {
  name     = "${local.vm_name}-disk.qcow2"
  pool     = "default"
  capacity = 42949672960
  target = {
    format = {
      type = "qcow2"
    }
  }
  backing_store = {
    path = libvirt_volume.base.path
    format = {
      type = "qcow2"
    }
  }
}

resource "libvirt_cloudinit_disk" "init" {
  name      = "${local.vm_name}-cloudinit"
  meta_data = ""

  user_data = templatefile("${path.module}/cloud-init.yaml", {
    username    = local.username
    agent_token = coder_agent.main.token
    access_url  = data.coder_workspace.me.access_url
  })

  network_config = <<-EOF
    version: 2
    ethernets:
      enp0s3:
        dhcp4: true
  EOF
}

resource "libvirt_volume" "cloudinit_iso" {
  name = "${local.vm_name}-cloudinit.iso"
  pool = "default"
  target = {
    format = {
      type = "iso"
    }
  }
  create = {
    content = {
      url = libvirt_cloudinit_disk.init.path
    }
  }

  lifecycle {
    replace_triggered_by = [libvirt_cloudinit_disk.init]
  }
}

resource "libvirt_domain" "workspace" {
  name        = local.vm_name
  type        = "kvm"
  memory      = 8192
  memory_unit = "MiB"
  vcpu        = 4
  running     = true

  cpu = {
    mode = "host-passthrough"
  }

  os = {
    type = "hvm"
  }

  devices = {
    disks = [
      {
        device = "disk"
        driver = {
          name = "qemu"
          type = "qcow2"
        }
        source = {
          volume = {
            pool   = "default"
            volume = libvirt_volume.workspace.name
          }
        }
        target = {
          bus = "virtio"
          dev = "vda"
        }
      },
      {
        device = "cdrom"
        source = {
          volume = {
            pool   = "default"
            volume = libvirt_volume.cloudinit_iso.name
          }
        }
        target = {
          bus = "sata"
          dev = "sda"
        }
      }
    ]

    interfaces = [
      {
        model = {
          type = "virtio"
        }
        source = {
          bridge = {
            bridge = "br0"
          }
        }
      }
    ]

    channels = [
      {
        source = {
          unix = {}
        }
        target = {
          virt_io = {
            name = "org.qemu.guest_agent.0"
          }
        }
      }
    ]

    consoles = [
      {
        target = {
          type = "serial"
          port = 0
        }
      }
    ]

    graphics = [
      {
        spice = {
          auto_port = true
          listen    = "127.0.0.1"
        }
      }
    ]
  }
}

data "external" "vm_ip" {
  program = ["python3", "${path.module}/get_vm_ip.py"]
  query = {
    vm_name = libvirt_domain.workspace.name
  }
  depends_on = [libvirt_domain.workspace]
}

resource "ansible_host" "workspace" {
  name   = data.external.vm_ip.result["ip"]
  groups = ["dev"]
  variables = {
    ansible_user                 = local.username
    ansible_ssh_private_key_file = "/home/coder/.ssh/id_ed25519"
    ansible_ssh_common_args      = "-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null"
    ansible_python_interpreter   = "/usr/bin/python3"
  }
  depends_on = [libvirt_domain.workspace]
}
