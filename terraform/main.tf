terraform {
  required_providers {
    docker = {
      source  = "kreuzwerker/docker"
      version = "~> 4.0"
    }
  }
}

provider "docker" {
  host = "unix:///var/run/docker.sock"
}

# Because there is no systemd in docker containers, we need to have a script that starts the node_exporter on start up
locals {
  resume_node_exporter = <<-SHELL
    if [ -x /usr/local/bin/start-node-exporter ]; then
      /usr/local/bin/start-node-exporter >/var/log/node_exporter.log 2>&1 &
    fi
  SHELL

  setup_cmds = {
    ansible = "apk add --no-cache docker-cli py3-requests tar && ansible-galaxy collection install community.docker"
    ubuntu  = "apt-get update && apt-get install -y python3 sudo curl tar procps iputils-ping"
    rocky   = "dnf install -y python3 sudo curl tar procps-ng iputils"
  }

  container_commands = {
    for name, cmd in local.setup_cmds :
    name => ["${local.resume_node_exporter}${cmd} && exec tail -f /dev/null"]
  }
}

# create project network
resource "docker_network" "project-net" {
  name = "project-net"
}

# prometheus container
resource "docker_image" "prometheus" {
  # Commit hash of latest image as of Dec 3, 2026
  name         = "prom/prometheus:v3.16.0@sha256:e04987641b57704f408e31f6373ba4138ecf27cb4a165d24aabb6c38fddd0f06"
  keep_locally = false
}

resource "docker_container" "prometheus-srv" {
  image = docker_image.prometheus.image_id
  name  = "prometheus-srv"

  # the docker provider reads network_mode back as "bridge" and would
  # otherwise destroy and recreate this container on every apply
  lifecycle {
    ignore_changes = [network_mode]
  }

  # enable lifecycle API for ansible
  command = [
    "--config.file=/etc/prometheus/prometheus.yml",
    "--storage.tsdb.path=/prometheus",
    "--web.enable-lifecycle"
  ]

  ports {
    internal = 9090
    external = var.prometheus_ext_port
  }

  networks_advanced {
    name    = docker_network.project-net.name
    aliases = ["prometheus-srv"]
  }
}

# grafana container
resource "docker_image" "grafana" {
  # Commit hash of latest image as of Dec 3, 2026
  name         = "grafana/grafana:13.3.2@sha256:cb18d7a4c6deda57981d74e8e852d2e25ae915e11708dbb9abd8b099f4a156eb"
  keep_locally = false
}

resource "docker_container" "grafana-srv" {
  image = docker_image.grafana.image_id
  name  = "grafana-srv"

  # admin password; only applied when Grafana creates its database (a new container)
  env = ["GF_SECURITY_ADMIN_PASSWORD=${var.grafana_admin_password}"]

  # the docker provider reads network_mode back as "bridge" and would
  # otherwise destroy and recreate this container on every apply
  lifecycle {
    ignore_changes = [network_mode]
  }

  ports {
    internal = 3000
    external = var.grafana_ext_port
  }

  # allow container to be reachable by hostname
  networks_advanced {
    name    = docker_network.project-net.name
    aliases = ["grafana-srv"]
  }
}

# ansible control container
resource "docker_image" "ansible" {
  # Commit hash of latest image as of Dec 3, 2026
  name         = "alpine/ansible:2.21.0@sha256:4eb8563ae4d14f7ed96ea05cc8f4286005c2d0558fbbc0f9ed3029b01d89fa54"
  keep_locally = false
}

resource "docker_container" "ansible-srv" {
  image = docker_image.ansible.image_id
  name  = "ansible-srv"

  # read by ansible/group_vars/all.yml for Grafana API calls
  env = [
    "ANSIBLE_CONFIG=/ansible/ansible.cfg",
    "GRAFANA_ADMIN_PASSWORD=${var.grafana_admin_password}",
  ]

  # the docker provider reads network_mode back as "bridge" and would
  # otherwise destroy and recreate this container on every apply
  lifecycle {
    ignore_changes = [network_mode]
  }

  # install docker-cli
  entrypoint = ["/bin/sh", "-c"]
  command    = ["${local.resume_node_exporter}apk add --no-cache docker-cli py3-requests tar && ansible-galaxy collection install community.docker && tail -f /dev/null"]

  # mount docker
  volumes {
    host_path      = "/var/run/docker.sock"
    container_path = "/var/run/docker.sock"
  }

  # mount ansible files
  volumes {
    host_path      = abspath("${path.module}/../ansible")
    container_path = "/ansible"
  }

  # allow container to be reachable by hostname
  networks_advanced {
    name    = docker_network.project-net.name
    aliases = ["ansible-srv"]
  }
}

# managed ubuntu node
resource "docker_image" "ubuntu-26_04" {
  # Commit hash of latest image as of Dec 3, 2026
  name         = "ubuntu:26.04@sha256:d66b366dac61b575bee2aef07e9c26e8070096fbe84a3d4d3eb0da069b5d76db"
  keep_locally = false
}

resource "docker_container" "ubuntu-mngd" {
  image = docker_image.ubuntu-26_04.image_id
  name  = "ubuntu-mngd"

  # the docker provider reads network_mode back as "bridge" and would
  # otherwise destroy and recreate this container on every apply
  lifecycle {
    ignore_changes = [network_mode]
  }

  # install python3 and common tools for ansible, then keep alive
  entrypoint = ["/bin/sh", "-c"]
  command    = ["${local.resume_node_exporter}apt-get update && apt-get install -y python3 sudo curl tar procps iputils-ping && tail -f /dev/null"]

  # allow container to be reachable by hostname
  networks_advanced {
    name    = docker_network.project-net.name
    aliases = ["node-ubuntu"]
  }
}

# managed rocky node
resource "docker_image" "rocky-10" {
  # Commit hash of latest image as of Dec 3, 2026
  name         = "rockylinux/rockylinux:10@sha256:d24beedc58f79b9e0e9289fedaa4fcbcbe692b1438883a86f177fd7c51053ca8"
  keep_locally = false
}

resource "docker_container" "rocky-mngd" {
  image = docker_image.rocky-10.image_id
  name  = "rocky-mngd"

  # the docker provider reads network_mode back as "bridge" and would
  # otherwise destroy and recreate this container on every apply
  lifecycle {
    ignore_changes = [network_mode]
  }

  # install python3 and common tools for ansible, then keep alive
  entrypoint = ["/bin/sh", "-c"]
  command    = ["${local.resume_node_exporter}dnf install -y python3 sudo curl tar procps-ng iputils && tail -f /dev/null"]

  # allow container to be reachable by hostname
  networks_advanced {
    name    = docker_network.project-net.name
    aliases = ["node-rocky"]
  }
}
