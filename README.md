--Prerequisites--
1. Docker
2. Terraform

--Installation--
1. Clone repository
2. Navigate to the 'terraform' directory
3. Run 'terraform init'
4. Run 'terraform plan'
5. Run 'terraform apply'
6. Open an interactive shell with ansible-srv using 'docker exec -it -w /ansible ansible-srv /bin/sh'
7. Run ansible-playbook cmds in this order:
7a. ansible-playbook -i inventory.inv install-node-exporter.yaml 
7b. ansible-playbook -i inventory.inv configure-monitoring.yaml 
7c. ansible-playbook -i inventory.inv configure-alerts.yaml 
7d. ansible-playbook -i inventory.inv configure-dashboard.yaml 

Graf User/Password: admin/admin1234