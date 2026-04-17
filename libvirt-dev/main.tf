terraform {
  required_providers {
    coder = {
      source = "coder/coder"
    }
    libvirt = {
      source  = "dmacvicar/libvirt"
      version = "~> 0.9"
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

resource "coder_script" "dev_tools" {
  agent_id           = coder_agent.main.id
  display_name       = "Install Dev Tools"
  icon               = "/icon/terminal.svg"
  script             = <<-SCRIPT
    #!/bin/bash
    set -euo pipefail
    export HOME=/home/${local.username}

    if [ -f /var/lib/dev-tools-installed ]; then
      echo "Dev tools already installed, skipping."
      exit 0
    fi

    echo "==> Writing playbook..."
    cat > "$HOME/playbook.yml" << 'PLAYBOOKEOF'
---
- name: Dev workspace setup
  hosts: localhost
  connection: local
  become: false
  vars:
    username: "{{ lookup('env', 'USER') }}"
    home: "{{ lookup('env', 'HOME') }}"
    brew_prefix: "/home/linuxbrew/.linuxbrew"

  tasks:

    # ── System packages ────────────────────────────────────────────────────────
    - name: Update apt cache
      become: true
      ansible.builtin.apt:
        update_cache: true
        cache_valid_time: 3600

    - name: Install system packages
      become: true
      ansible.builtin.apt:
        name:
          - git
          - curl
          - wget
          - unzip
          - build-essential
          - pkg-config
          - libssl-dev
          - libffi-dev
          - python3-dev
          - jq
          - stow
          - zsh
          - qemu-guest-agent
        state: present

    - name: Enable qemu-guest-agent
      become: true
      ansible.builtin.systemd:
        name: qemu-guest-agent
        enabled: true
        state: started

    # ── Shell ──────────────────────────────────────────────────────────────────
    - name: Set zsh as default shell
      become: true
      ansible.builtin.user:
        name: "{{ username }}"
        shell: /bin/zsh


    - name: Install oh-my-zsh
      ansible.builtin.shell:
        cmd: RUNZSH=no CHSH=no sh -c "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)"
        creates: "{{ home }}/.oh-my-zsh"

    - name: Set oh-my-zsh plugins
      ansible.builtin.lineinfile:
        path: "{{ home }}/.zshrc"
        regexp: '^plugins='
        line: 'plugins=(git docker golang)'

    # ── Node.js / npm ──────────────────────────────────────────────────────────
    - name: Add NodeSource LTS repo
      become: true
      ansible.builtin.shell:
        cmd: curl -fsSL https://deb.nodesource.com/setup_lts.x | bash -
        creates: /etc/apt/sources.list.d/nodesource.list

    - name: Install Node.js
      become: true
      ansible.builtin.apt:
        name: nodejs
        state: present
        update_cache: true

    # ── Homebrew ───────────────────────────────────────────────────────────────
    - name: Install Homebrew
      ansible.builtin.shell:
        cmd: NONINTERACTIVE=1 /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
        creates: "{{ brew_prefix }}/bin/brew"

    - name: Add brew shellenv to .zshrc
      ansible.builtin.lineinfile:
        path: "{{ home }}/.zshrc"
        line: 'eval "$({{ brew_prefix }}/bin/brew shellenv)"'
        create: true

    - name: Add brew shellenv to .zprofile
      ansible.builtin.lineinfile:
        path: "{{ home }}/.zprofile"
        line: 'eval "$({{ brew_prefix }}/bin/brew shellenv)"'
        create: true

    # ── Languages via brew ─────────────────────────────────────────────────────
    - name: Install Go via brew
      community.general.homebrew:
        name: go
        state: present
        path: "{{ brew_prefix }}/bin"

    - name: Add GOPATH/bin to PATH in .zshrc
      ansible.builtin.lineinfile:
        path: "{{ home }}/.zshrc"
        line: 'export PATH=$PATH:$(go env GOPATH)/bin'
        create: true

    - name: Install Rust via brew
      community.general.homebrew:
        name: rust
        state: present
        path: "{{ brew_prefix }}/bin"

    - name: Install rust-analyzer via brew
      community.general.homebrew:
        name: rust-analyzer
        state: present
        path: "{{ brew_prefix }}/bin"

    # ── CLI tools via brew ────────────────────────────────────────────────────
    - name: Install fzf via brew
      community.general.homebrew:
        name: fzf
        state: present
        path: "{{ brew_prefix }}/bin"

    - name: Install ripgrep via brew
      community.general.homebrew:
        name: ripgrep
        state: present
        path: "{{ brew_prefix }}/bin"

    - name: Install fd via brew
      community.general.homebrew:
        name: fd
        state: present
        path: "{{ brew_prefix }}/bin"

    - name: Install tmux via brew
      community.general.homebrew:
        name: tmux
        state: present
        path: "{{ brew_prefix }}/bin"

    - name: Install lazygit via brew
      community.general.homebrew:
        name: lazygit
        state: present
        path: "{{ brew_prefix }}/bin"

    # ── opencode ───────────────────────────────────────────────────────────────
    - name: Install opencode via brew
      community.general.homebrew:
        name: opencode
        state: present
        path: "{{ brew_prefix }}/bin"

    # ── Python uv ─────────────────────────────────────────────────────────────
    - name: Install uv via brew
      community.general.homebrew:
        name: uv
        state: present
        path: "{{ brew_prefix }}/bin"

    - name: Add uv shell completion to .zshrc
      ansible.builtin.lineinfile:
        path: "{{ home }}/.zshrc"
        line: 'eval "$(uv generate-shell-completion zsh)"'
        create: true

    # ── Neovim ─────────────────────────────────────────────────────────────────
    - name: Install Neovim
      become: true
      ansible.builtin.shell:
        cmd: |
          curl -fsSL https://github.com/neovim/neovim/releases/latest/download/nvim-linux-x86_64.tar.gz \
            | tar -C /usr/local --strip-components=1 -xz
        creates: /usr/local/bin/nvim

    # ── Dotfiles ───────────────────────────────────────────────────────────────
    - name: Clone dotfiles
      ansible.builtin.git:
        repo: https://github.com/Pesokrava/dotfiles.git
        dest: "{{ home }}/dotfiles"
        update: false

    - name: Run dotfiles install script
      ansible.builtin.shell:
        cmd: bash install.sh
        chdir: "{{ home }}/dotfiles"
        creates: "{{ home }}/.dotfiles-installed"
PLAYBOOKEOF

    echo "==> Running Ansible playbook..."
    ansible-playbook "$HOME/playbook.yml" -v

    sudo touch /var/lib/dev-tools-installed
    echo "==> All done."
  SCRIPT
  run_on_start       = true
  start_blocks_login = false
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
