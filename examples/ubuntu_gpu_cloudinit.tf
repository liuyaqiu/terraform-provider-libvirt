terraform {
  required_providers {
    libvirt = {
      source = "dmacvicar/libvirt"
    }
  }
}

provider "libvirt" {
  uri = "qemu:///session"
}

# Base ubuntu Linux cloud image stored in the default pool.
resource "libvirt_volume" "ubuntu_base" {
  name = "ubuntu-24.04-base.qcow2"
  pool = "default"

  target = {
    format = {
      type = "qcow2"
    }
  }

  create = {
    content = {
      url = "https://cloud-images.ubuntu.com/noble/20251213/noble-server-cloudimg-amd64.img"
    }
  }
}

# Writable copy-on-write layer for the VM.
resource "libvirt_volume" "ubuntu_disk" {
  name     = "ubuntu-vm.qcow2"
  pool     = "default"
  capacity = 42949672960

  target = {
    format = {
      type = "qcow2"
    }
  }

  backing_store = {
    path = libvirt_volume.ubuntu_base.path
    format = {
      type = "qcow2"
    }
  }
}

# Cloud-init seed ISO.
resource "libvirt_cloudinit_disk" "ubuntu_seed" {
  name = "ubuntu-cloudinit"

  user_data = <<-EOF
    #cloud-config
    users:
      - name: ubuntu
        groups: sudo
        shell: /bin/bash
        sudo: ['ALL=(ALL) NOPASSWD:ALL']
        lock_passwd: false
        passwd: $6$rounds=4096$saltysalt$YGq6p2l3KHpJmOlxBf3vV8S9bsKqzd8VX7MxEz1qw3Q5L0T2W8R9Y3P5X6N7M8Q9L0T2W8R9Y3P5X6N7M8
        ssh_authorized_keys:
          - ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKDhxfmJ8l1v9ikVBmw/TV20113lVBHIRIJEmEoUuuIb liuyaqiu@LYQ

    chpasswd:
      list: |
        ubuntu:ubuntu
      expire: false

    ssh_pwauth: false

    packages:
      - openssh-server
      - net-tools
      - iputils-ping
      - wget

    runcmd:
      # install fastfetch
      - wget -O /tmp/fastfetch.deb https://github.com/fastfetch-cli/fastfetch/releases/download/2.56.1/fastfetch-linux-amd64.deb
      - dpkg -i /tmp/fastfetch.deb
      - rm /tmp/fastfetch.deb
      # install bazelisk
      - wget -O /tmp/bazelisk.deb https://github.com/bazelbuild/bazelisk/releases/download/v1.27.0/bazelisk-amd64.deb
      - dpkg -i /tmp/bazelisk.deb
      - rm /tmp/bazelisk.deb
      # add NVIDIA driver and utils
      - apt install -y linux-headers-$(uname -r)
      - wget -O /tmp/cuda-keyring.deb https://developer.download.nvidia.com/compute/cuda/repos/ubuntu2404/x86_64/cuda-keyring_1.1-1_all.deb
      - dpkg -i /tmp/cuda-keyring.deb
      - rm /tmp/cuda-keyring.deb
      - apt update
      - apt upgrade
      - apt install -y nvidia-driver-pinning-590
      - apt install -y libnvidia-compute
      - apt install -y nvidia-dkms-open
      # install Docker and Docker Compose
      - apt install -y ca-certificates curl
      - install -m 0755 -d /etc/apt/keyrings
      - curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
      - chmod a+r /etc/apt/keyrings/docker.asc
      - echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" | tee /etc/apt/sources.list.d/docker.list > /dev/null
      - apt update
      - apt install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
      - usermod -aG docker ubuntu
      - newgrp docker
      - systemctl enable docker
      - systemctl start docker

    timezone: UTC
  EOF

  meta_data = <<-EOF
    instance-id: ubuntu-001
    local-hostname: ubuntu-vm
  EOF

  network_config = <<-EOF
    version: 2
    ethernets:
      enp1s0:
        dhcp4: false
        addresses:
          - 192.168.88.100/24
        routes:
          - to: default
            via: 192.168.88.3
        nameservers:
          addresses:
            - 192.168.88.3
  EOF
}

# Upload the cloud-init ISO into the pool.
resource "libvirt_volume" "ubuntu_seed_volume" {
  name = "ubuntu-cloudinit.iso"
  pool = "default"

  create = {
    content = {
      url = libvirt_cloudinit_disk.ubuntu_seed.path
    }
  }
}

# Virtual machine definition.
resource "libvirt_domain" "ubuntu" {
  name   = "ubuntu-vm"
  memory = 4194304
  vcpu   = 2
  type   = "kvm"

  os = {
    type         = "hvm"
    type_arch    = "x86_64"
    type_machine = "q35"
  }

  devices = {
    disks = [
      {
        driver = {
          type = "qcow2"
        }
        source = {
          volume = {
            pool   = libvirt_volume.ubuntu_disk.pool
            volume = libvirt_volume.ubuntu_disk.name
          }
        }
        target = {
          dev = "vda"
          bus = "virtio"
        }
        boot_order = 1
      },
      {
        device = "cdrom"
        source = {
          volume = {
            pool   = libvirt_volume.ubuntu_seed_volume.pool
            volume = libvirt_volume.ubuntu_seed_volume.name
          }
        }
        target = {
          dev = "sda"
          bus = "sata"
        }
        boot_order = 2
      }
    ]

    interfaces = [
      {
        model = {
          type = "virtio"
        }
        source = {
          # use host machines existing bridge
          bridge = {
            bridge = "br0"
          }
          # use libvirtd managed network
          # network = {
          #   name = "default"
          # }
        }
      }
    ]

    graphics = [
      {
        vnc = {
          auto_port = true
          listen    = "127.0.0.1"
        }
      }
    ]

    hostdevs = [
      {
        # NVIDIA GPU passthrough
        managed = true
        subsys_pci = {
          source = {
            address = {
              bus = 1
            }
          }
        }
      }
    ]
  }

  running = true
}
