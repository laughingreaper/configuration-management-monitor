#!/usr/bin/env bash
# Deploy the monitoring lab: Terraform containers, then Ansible configuration.
#
# Usage:
#   ./deploy.sh            full deploy (terraform apply, then all playbooks)
#   ./deploy.sh -y         same, without the Terraform confirmation prompt
#   ./deploy.sh ansible    re-run the playbooks only (containers already up)
#   ./deploy.sh down [-y]  destroy all containers and the network
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TF_DIR="$ROOT/terraform"
PLAYBOOKS=(
  install-node-exporter.yaml
  configure-monitoring.yaml
  configure-alerts.yaml
  configure-dashboard.yaml
)
WAIT_TIMEOUT=60 # seconds to wait for each container to finish its startup installs

ACTION="up"
AUTO_APPROVE=()
for arg in "$@"; do
  case "$arg" in
    up | ansible | down) ACTION="$arg" ;;
    -y | --yes) AUTO_APPROVE=(-auto-approve) ;;
    -h | --help) sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown argument: $arg (see --help)" >&2; exit 2 ;;
  esac
done

if [[ -t 1 ]]; then
  BOLD=$'\e[1m'; GREEN=$'\e[32m'; RED=$'\e[31m'; RESET=$'\e[0m'
else
  BOLD=""; GREEN=""; RED=""; RESET=""
fi
step() { echo; echo "${BOLD}==> $*${RESET}"; }
ok()   { echo "${GREEN}  ok${RESET} $*"; }
die()  { echo "${RED}error:${RESET} $*" >&2; exit 1; }

check_prereqs() {
  step "Checking prerequisites"
  command -v docker >/dev/null || die "docker is not installed"
  docker info >/dev/null 2>&1 \
    || die "cannot reach the Docker daemon (is it running? are you root or in the docker group?)"
  ok "docker"
  if [[ "$ACTION" != "ansible" ]]; then
    command -v terraform >/dev/null || die "terraform is not installed"
    ok "terraform"
    if [[ ! -f "$TF_DIR/terraform.tfvars" ]]; then
      echo "  note: terraform/terraform.tfvars not found, using defaults" \
           "(ports 3000/9090, Grafana password 'admin')"
    fi
  fi
}

# wait_for <description> <container> <shell command run inside it>
wait_for() {
  local desc="$1" container="$2" cmd="$3" waited=0
  printf '  waiting for %s ' "$desc"
  until docker exec "$container" sh -c "$cmd" >/dev/null 2>&1; do
    if (( waited >= WAIT_TIMEOUT )); then
      echo
      die "$desc not ready after ${WAIT_TIMEOUT}s (check: docker logs $container)"
    fi
    printf '.'
    sleep 3
    waited=$((waited + 3))
  done
  echo " ${GREEN}ready${RESET}"
}

terraform_apply() {
  step "Provisioning containers with Terraform"
  terraform -chdir="$TF_DIR" init -input=false >/dev/null
  ok "terraform init"
  terraform -chdir="$TF_DIR" apply -compact-warnings "${AUTO_APPROVE[@]}"
}

# wait_startup <description> <container>
# Every container's startup command installs packages and ends with
# "tail -f /dev/null", so that process existing means the installs are done.
# Checked from the host with "docker top", so it needs no tools inside the container.
wait_startup() {
  local desc="$1" container="$2" waited=0
  printf '  waiting for %s ' "$desc"
  until docker top "$container" -o pid,args 2>/dev/null | grep -q 'tail -f /dev/null$'; do
    if (( waited >= WAIT_TIMEOUT )); then
      echo
      die "$desc not ready after ${WAIT_TIMEOUT}s (check: docker logs $container; docker top $container)"
    fi
    printf '.'
    sleep 3
    waited=$((waited + 3))
  done
  echo " ${GREEN}ready${RESET}"
}

wait_for_containers() {
  step "Waiting for containers to finish their startup installs"
  wait_startup "ansible-srv (docker-cli, community.docker)" ansible-srv
  wait_startup "ubuntu-mngd (apt packages)" ubuntu-mngd
  wait_startup "rocky-mngd (dnf packages)" rocky-mngd
  # services must answer before the playbooks call their reload APIs
  wait_for "Prometheus" ansible-srv 'wget -qO- http://prometheus-srv:9090/-/ready'
  wait_for "Grafana" ansible-srv 'wget -qO- http://grafana-srv:3000/api/health'
}

run_playbooks() {
  step "Configuring with Ansible"
  local tty=()
  [[ -t 1 ]] && tty=(-t)
  docker exec "${tty[@]}" -w /ansible ansible-srv ansible-playbook "${PLAYBOOKS[@]}"
}

print_summary() {
  local grafana prometheus
  grafana="$(docker port grafana-srv 3000/tcp 2>/dev/null | head -1 | sed 's/^0\.0\.0\.0/localhost/')"
  prometheus="$(docker port prometheus-srv 9090/tcp 2>/dev/null | head -1 | sed 's/^0\.0\.0\.0/localhost/')"
  step "Done"
  echo "  Grafana:     http://${grafana:-localhost:3000}   (user admin, password from terraform.tfvars)"
  echo "  Prometheus:  http://${prometheus:-localhost:9090}/targets"
  echo "  Ansible:     docker exec -it -w /ansible ansible-srv /bin/sh"
}

case "$ACTION" in
  up)
    check_prereqs
    terraform_apply
    wait_for_containers
    run_playbooks
    print_summary
    ;;
  ansible)
    check_prereqs
    wait_for_containers
    run_playbooks
    print_summary
    ;;
  down)
    check_prereqs
    step "Destroying containers with Terraform"
    terraform -chdir="$TF_DIR" destroy -compact-warnings "${AUTO_APPROVE[@]}"
    ;;
esac
