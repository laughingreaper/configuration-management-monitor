# Docker monitoring lab

Prometheus scrapes five targets. Grafana shows the metrics and evaluates alerts.

## Quick deploy (Linux)

`deploy.sh` runs the whole setup: it checks for Docker and Terraform, applies Terraform, waits for each container's startup installs, runs the four playbooks, and prints the URLs. Run it as root or as a member of the `docker` group.

```sh
./deploy.sh            # full deploy; Terraform asks before changing anything
./deploy.sh -y         # full deploy without the confirmation prompt
./deploy.sh ansible    # re-run only the playbooks
./deploy.sh down       # destroy the containers and network
```

The sections below describe the same steps by hand.

## Start the lab

Use a Linux Docker engine. On Windows, start Docker Desktop in Linux container mode. Run these commands from the repository root.

**Windows PowerShell**

```powershell
$repo = (Get-Location).Path
$dockerPath = '/run/desktop/mnt/host/' + $repo.Substring(0,1).ToLowerInvariant() + $repo.Substring(2).Replace('\','/')

function Invoke-MonitoringTerraform {
    docker run --rm --mount "type=bind,source=$repo,target=$dockerPath" --mount "type=bind,source=/var/run/docker.sock,target=/var/run/docker.sock" --workdir "$dockerPath/terraform" hashicorp/terraform:1.10.5 @args
}

Invoke-MonitoringTerraform init
Invoke-MonitoringTerraform plan
Invoke-MonitoringTerraform apply
```

**Linux with Terraform installed**

```sh
terraform -chdir=terraform init
terraform -chdir=terraform plan
terraform -chdir=terraform apply
```

For custom ports or a Grafana password, copy `terraform/terraform.tfvars.empty` to `terraform/terraform.tfvars` and edit it before applying. Grafana uses the configured password when it creates its database. Ansible uses that same setting for API calls.

Once the controller and nodes finish installing packages, run this from the host. If startup is slow, check `docker logs ansible-srv`, `docker logs ubuntu-mngd`, and `docker logs rocky-mngd`.

```sh
docker exec -w /ansible ansible-srv ansible-playbook site.yaml
```

Expect `failed=0` and `unreachable=0` for all three hosts. Rerun `site.yaml` after Terraform replaces containers so Ansible can install the exporter launcher and restore monitoring configuration.

## Verify in your browser

- [Prometheus Targets](http://localhost:9090/targets) should show five **UP** targets, including the three Node Exporters on port 9100.
- [Managed Nodes Overview](http://localhost:3000/d/managed-nodes-overview) shows metrics by node. Sign in as `admin` with your configured password, or `admin` if you kept the default. Allow a minute for rate panels to populate.
- [Grafana Alert Rules](http://localhost:3000/alerting/list) lists four rules in the **Infrastructure** folder under **infrastructure-alerts**.

Use your configured host ports if they differ from the defaults.

## Test Rocky restart recovery

1. Run `docker stop rocky-mngd`. In Prometheus, wait for `rocky-mngd:9100` to go **DOWN**. In Grafana, wait for the Rocky instance of **Target Down** to go from **Pending** to **Firing**. This can take about two minutes.
2. Run `docker start rocky-mngd`. Its exporter should start automatically. Confirm that the target returns to **UP** and the alert instance returns to **Normal**.
3. If the exporter stays down, check `docker exec rocky-mngd cat /var/log/node_exporter.log` and run the Rocky recovery play below. This also recovers from stopping only the exporter process. For an older deployment, apply the updated Terraform configuration and rerun `site.yaml` to enable automatic startup.

```sh
docker exec -w /ansible ansible-srv ansible-playbook install-node-exporter.yaml --limit rocky
```

## Remove the lab

Run `Invoke-MonitoringTerraform destroy` on Windows or `terraform -chdir=terraform destroy` on Linux from the same checkout. Review the plan before confirming. This removes the lab containers and their data.
