# Docker monitoring lab

Terraform creates the Docker network and five containers. Ansible installs Node Exporter on the Ubuntu, Rocky Linux, and Ansible containers, then provisions Prometheus and Grafana. Prometheus scrapes those three exporters, Grafana, and itself. Grafana shows the metrics in **Managed Nodes Overview** and evaluates four alert rules.

## Quick deploy (Linux)

`deploy.sh` runs the whole setup: it checks for Docker and Terraform, applies Terraform, waits for each container's startup installs, runs the four playbooks, and prints the URLs. Run it as root or as a member of the `docker` group.

```sh
./deploy.sh            # full deploy; Terraform asks before changing anything
./deploy.sh -y         # full deploy without the confirmation prompt
./deploy.sh ansible    # re-run only the playbooks
./deploy.sh down       # destroy the containers and network
```

The sections below describe the same steps by hand.

## Start the stack

Use a local Docker engine with Linux containers. Start Docker Desktop on Windows and wait until `docker info --format '{{.OSType}}'` reports `linux`. Run the commands from the repository root. The first deployment downloads images and packages.

### Windows with Docker Desktop and PowerShell

Use the Terraform container so Terraform can reach the Linux Docker socket. The bind mount uses the Docker Desktop host path for a checkout on a Windows drive. Terraform state is written to the checkout's `terraform` directory so subsequent runs can manage the same resources.

```powershell
$repo = (Get-Location).Path
$dockerPath = '/run/desktop/mnt/host/' + $repo.Substring(0,1).ToLowerInvariant() + $repo.Substring(2).Replace('\','/')

function Invoke-MonitoringTerraform {
    docker run --rm --mount "type=bind,source=$repo,target=$dockerPath" --mount "type=bind,source=/var/run/docker.sock,target=/var/run/docker.sock" --workdir "$dockerPath/terraform" hashicorp/terraform:1.10.5 @args
}

Invoke-MonitoringTerraform init
Invoke-MonitoringTerraform validate
Invoke-MonitoringTerraform plan
Invoke-MonitoringTerraform apply
```

### Linux with Terraform installed

```sh
terraform -chdir=terraform init
terraform -chdir=terraform validate
terraform -chdir=terraform plan
terraform -chdir=terraform apply
```

Grafana and Prometheus are published on host ports 3000 and 9090 by default. If a port is already in use, set unused ports in `terraform/terraform.tfvars` and substitute them in the URLs below. These are example values.

```hcl
grafana_ext_port    = 18300
prometheus_ext_port = 19090
grafana_admin_password = "choose-a-lab-password"
```

The Grafana admin password defaults to `admin` and is set when Grafana initializes a new database. Terraform passes the same password to the Ansible controller. If you already changed the password in Grafana, use that password in the Terraform variable.

## Run the Ansible playbooks

Check startup logs with `docker logs ansible-srv`, `docker logs ubuntu-mngd`, and `docker logs rocky-mngd`. Wait for the controller's collection install and both nodes' package installs to finish. Then run the following from the host shell in order. The site playbook runs exporter installation, monitoring configuration, dashboard provisioning, and alert provisioning in order. The play recaps should show `failed=0` and `unreachable=0`. The exporter recap should list all three managed hosts.

```sh
docker exec -w /ansible ansible-srv ansible --version
docker exec -w /ansible ansible-srv ansible-playbook site.yaml
```

The version output should show `config file = /ansible/ansible.cfg`. Terraform sets the path explicitly because Ansible can skip automatic config discovery on Docker Desktop's writable bind mount. If you're using an older controller and need to run a play before applying Terraform, add `-e ANSIBLE_CONFIG=/ansible/ansible.cfg` after `docker exec`. Apply Terraform and rerun `site.yaml` after updating the checkout or replacing any container.

The monitoring playbook provisions the datasource UID `prometheus` used by the alert rules. On an older deployment, it replaces the lab's same-name datasource if it points at `http://prometheus-srv:9090` and has a different UID. If you made custom Grafana dashboards that explicitly reference the old UID, switch those panels to the provisioned **Prometheus** datasource. The alert group evaluates every 30 seconds to align with Grafana's scheduler.

## Verify it in your browser

1. Open [Prometheus Targets](http://localhost:9090/targets). Expect five **UP** targets after the first few scrapes. The **node-exporter** group should show `ubuntu-mngd:9100`, `rocky-mngd:9100`, and `ansible-srv:9100`. The other two targets are `localhost:9090` and `grafana-srv:3000`. Expand a target to inspect its last scrape and any error.
2. Open [Managed Nodes Overview](http://localhost:3000/d/managed-nodes-overview) in Grafana. Sign in as `admin` with the password from your Terraform configuration. When using the default `admin` password, Grafana may prompt you to change it. Keep Grafana and the Terraform password setting in sync so the playbooks can authenticate. Use the **Node** filter to switch between exporters. Allow a minute of scrapes for rate-based panels to populate. These are metrics exposed from within the Linux containers. Some CPU and memory metrics reflect the shared Linux kernel. The filesystem collector includes Docker's overlay root mount so the disk panel and rule have data.
3. Open [Grafana Alert Rules](http://localhost:3000/alerting/list). Expand **Infrastructure ÃƒÆ’Ã‚Â¢ÃƒÂ¢Ã¢â€šÂ¬Ã‚Â ÃƒÂ¢Ã¢â€šÂ¬Ã¢â€žÂ¢ infrastructure-alerts** and check for **Target Down**, **High CPU Usage**, **High Memory Usage**, and **Low Disk Space**. Open a rule to see its health and alert instances.

You can also inspect the API directly in the browser at [Prometheus target data](http://localhost:9090/api/v1/targets) and [Grafana rule state](http://localhost:3000/api/prometheus/grafana/api/v1/rules). Grafana uses your signed-in browser session for the API.

## Reproduce and recover from an exporter outage

Run this on the local lab after all five targets are **UP**. This stops only the Rocky exporter process.

```sh
docker exec rocky-mngd pkill -x node_exporter
```

Refresh Prometheus Targets until `rocky-mngd:9100` becomes **DOWN**. In Grafana, open **Target Down** and watch the Rocky instance move from **Pending** to **Firing**. Allow up to about two minutes for the scrape, rule evaluation, and one-minute pending period.

For a full container restart, stop Rocky, wait for the target and alert to change, then start it with `docker start rocky-mngd`. Container startup launches the exporter installed by Ansible. Prometheus should show **UP** after the next successful scrape, and Grafana should return to **Normal** after its next rule evaluation.

Apply the updated Terraform configuration and rerun `site.yaml` once to enable startup recovery on an existing deployment. Review the plan first. Terraform may replace the three containers that run Node Exporter to install the updated startup command.

If you stopped only the exporter process, or if its endpoint is still unavailable after a container restart, rerun the exporter play for Rocky.

```sh
docker exec -w /ansible ansible-srv ansible-playbook install-node-exporter.yaml --limit rocky
```

The play probes `/metrics` and starts the exporter if it is unavailable, then waits for HTTP 200. Capture the before, firing, and recovered screens if you need a record.

If the target stays **DOWN**, check `docker exec rocky-mngd cat /var/log/node_exporter.log` and the target's last scrape error. If Grafana rejects a reload, inspect `docker logs grafana-srv --tail 100` for the cause, then rerun the relevant playbook.

## Stop the lab

Use the same Terraform state and command from setup. On Windows run `Invoke-MonitoringTerraform destroy`. On Linux run `terraform -chdir=terraform destroy`. Review the plan before confirming. Destroy removes the lab containers and their local data.
