variable "grafana_ext_port" {
  description = "External port for Grafana"
  type        = number
  default     = 3000
}

variable "prometheus_ext_port" {
  description = "External port for Prometheus"
  type        = number
  default     = 9090
}

variable "grafana_admin_password" {
  description = "Grafana admin password, shared with ansible-srv for API calls"
  type        = string
  default     = "admin"
  sensitive   = true
}
