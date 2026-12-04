#!/usr/bin/env bash

# Installs Docker and/or Terraform on the current linux computer if missing.
# Supports ubuntu, debian, fedora, rhel, rocky, almalinux, and centos

set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

if [[ -t 1 ]]; then
  BOLD=$'\e[1m'; GREEN=$'\e[32m'; YELLOW=$'\e[33m'; RED=$'\e[31m'; RESET=$'\e[0m'
else
  BOLD=""; GREEN=""; YELLOW=""; RED=""; RESET=""
fi

step() { echo; echo "${BOLD}==> $*${RESET}"; }
ok()   { echo "${GREEN}  ok${RESET} $*"; }
warn() { echo "${YELLOW}warn:${RESET} $*"; }
die()  { echo "${RED}error:${RESET} $*" >&2; exit 1; }

run_step() {
  local description="$1"
  shift

  step "$description"
  "$@" || die "$description"
  ok "$description complete"
}

INSTALL_DOCKER=true
INSTALL_TERRAFORM=true

check_prereq() {
  [[ $EUID -eq 0 ]] || die "Please run this script as root or with sudo"

  step "Checking OS compatibility"
  if [[ -f /etc/os-release ]]; then
    . /etc/os-release
    ok "Loaded OS (${PRETTY_NAME:-${ID:-unknown}})"
  else
    die "Cannot detect OS (/etc/os-release not found)"
  fi

  step "Checking existing installations"
  if command -v terraform >/dev/null 2>&1; then
    INSTALL_TERRAFORM=false
    ok "Terraform already installed ($(terraform --version | head -n 1)) — skipping"
  fi

  if command -v docker >/dev/null 2>&1; then
    INSTALL_DOCKER=false
    ok "Docker already installed ($(docker --version)) — skipping"
  fi

  if [[ "$INSTALL_DOCKER" == false && "$INSTALL_TERRAFORM" == false ]]; then
    echo
    ok "Both Docker and Terraform are already installed. Nothing to do!"
    exit 0
  fi
}

check_prereq

configure_debian_ubuntu_docker_repo() {
  local distro="$1"
  local codename="$2"
  # Each command need || return 1 because the code should stop when any step fails
  curl -fsSL "https://download.docker.com/linux/${distro}/gpg" -o /etc/apt/keyrings/docker.asc || return 1
  chmod a+r /etc/apt/keyrings/docker.asc || return 1
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/${distro} ${codename} stable" \
    > /etc/apt/sources.list.d/docker.list || return 1
}

configure_debian_ubuntu_terraform_repo() {
  local distro="$1"
  local codename="$2"
  local repo_codename="$codename"

  # HashiCorp sometimes lags behind interim Ubuntu/Debian releases; fall back to latest LTS if missing
  if ! curl -fsI "https://apt.releases.hashicorp.com/dists/${repo_codename}/Release" >/dev/null 2>&1; then
    if [[ "$distro" == "ubuntu" ]]; then
      repo_codename="noble"
    else
      repo_codename="bookworm"
    fi
    warn "HashiCorp repo not yet published for '${codename}', falling back to '${repo_codename}'"
  fi

  # Each command need || return 1 because the code should stop when any step fails
  curl -fsSL https://apt.releases.hashicorp.com/gpg | gpg --dearmor --yes -o /usr/share/keyrings/hashicorp-archive-keyring.gpg || return 1
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] https://apt.releases.hashicorp.com ${repo_codename} main" \
    > /etc/apt/sources.list.d/hashicorp.list || return 1
}

install_debian_ubuntu() {
  local distro="$1"
  local packages=()

  run_step "Updating apt" apt-get update -y -qq
  run_step "Installing apt prerequisites" apt-get install -y -qq ca-certificates curl gnupg lsb-release
  
  local codename="${UBUNTU_CODENAME:-${VERSION_CODENAME:-$(lsb_release -cs 2>/dev/null || true)}}"
  [[ -z "$codename" ]] && die "Could not determine distribution codename"

  run_step "Creating apt keyrings directory" install -m 0755 -d /etc/apt/keyrings

  if [[ "$INSTALL_DOCKER" == true ]]; then
    run_step "Configuring Docker repository" configure_debian_ubuntu_docker_repo "$distro" "$codename"
    packages+=(docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin)
  fi

  if [[ "$INSTALL_TERRAFORM" == true ]]; then
    run_step "Configuring HashiCorp repository" configure_debian_ubuntu_terraform_repo "$distro" "$codename"
    packages+=(terraform)
  fi

  run_step "Refreshing apt package index" apt-get update -y -qq
  run_step "Installing ${packages[*]}" apt-get install -y -qq "${packages[@]}"
}

configure_rhel_fedora_repo() {
  local repo_url="$1"
  dnf config-manager addrepo --overwrite --from-repofile="$repo_url" 2>/dev/null || \
    dnf config-manager --add-repo "$repo_url"
}

install_rhel_fedora() {
  local distro="$1"
  local docker_distro="$2"
  local packages=()

  run_step "Installing dnf prerequisites" dnf install -y 'dnf-command(config-manager)' curl

  if [[ "$INSTALL_DOCKER" == true ]]; then
    run_step "Configuring Docker repository" configure_rhel_fedora_repo "https://download.docker.com/linux/${docker_distro}/docker-ce.repo"
    packages+=(docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin)
  fi

  if [[ "$INSTALL_TERRAFORM" == true ]]; then
    run_step "Configuring HashiCorp repository" configure_rhel_fedora_repo "https://rpm.releases.hashicorp.com/${distro}/hashicorp.repo"
    packages+=(terraform)
  fi

  run_step "Installing ${packages[*]}" dnf install -y "${packages[@]}"
}

case "${ID:-}" in
  ubuntu|debian) install_debian_ubuntu "${ID}" ;;
  fedora) install_rhel_fedora "fedora" "fedora" ;;
  centos) install_rhel_fedora "RHEL" "centos" ;;
  rhel|rocky|almalinux) install_rhel_fedora "RHEL" "rhel" ;;
  *) die "Unsupported distribution '${ID:-unknown}'" ;;
esac



# Turn on Docker
if [[ "$INSTALL_DOCKER" == true ]]; then
  if command -v systemctl >/dev/null 2>&1 && [[ -d /run/systemd/system ]]; then
    run_step "Enabling and starting Docker daemon" systemctl enable --now docker
  else
    warn "systemd not detected — skipping automatic Docker daemon start"
  fi

  if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
    groupadd -f docker
    run_step "Adding '${SUDO_USER}' to the 'docker' group" usermod -aG docker "${SUDO_USER}"
    ok "Note: Log out and back in for group membership to take effect."
  fi
fi

echo
ok "Installation complete!"
docker --version || true
terraform --version | head -n 1 || true