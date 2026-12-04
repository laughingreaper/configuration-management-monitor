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
}

# create project network
resource "docker_network" "project-net" {
  name = "project-net"
}

# prometheus container
resource "docker_image" "prometheus" {
  # Pick a stable version to avoid updates breaking setup
  # Avoid using sha hash to prevent cpu architecture issues
  name         = "prom/prometheus:v3.16.0"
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
  # Pick a stable version to avoid updates breaking setup
  # Avoid using sha hash to prevent cpu architecture issues
  name         = "grafana/grafana:13.3.2"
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
  # Pick a stable version to avoid updates breaking setup
  # Avoid using sha hash to prevent cpu architecture issues
  name         = "alpine/ansible:2.21.0"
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
  # Pick a stable version to avoid updates breaking setup
  # Avoid using sha hash to prevent cpu architecture issues
  name         = "ubuntu:26.04"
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
resource "docker_image" "rocky-9" {
  # Using rocky 9 instead of 10 because rocky 10 does not work with rles VMs due to CPU requirements
  # Pick a stable version to avoid updates breaking setup
  # Avoid using sha hash to prevent cpu architecture issues
  name         = "rockylinux/rockylinux:9"
  keep_locally = false
}

resource "docker_container" "rocky-mngd" {
  image = docker_image.rocky-9.image_id
  name  = "rocky-mngd"

  # the docker provider reads network_mode back as "bridge" and would
  # otherwise destroy and recreate this container on every apply
  lifecycle {
    ignore_changes = [network_mode]
  }

  # install python3 and common tools for ansible, then keep alive
  entrypoint = ["/bin/sh", "-c"]
  command    = ["${local.resume_node_exporter}dnf install -y --allowerasing python3 sudo curl tar procps-ng iputils && tail -f /dev/null"]

  # allow container to be reachable by hostname
  networks_advanced {
    name    = docker_network.project-net.name
    aliases = ["node-rocky"]
  }
}
