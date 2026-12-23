variable "name" {
  type        = string
  description = "Name prefix for resources in this module"
}

variable "tags" {
  type        = map(string)
  description = "Tags applied to resources in this module"
  default     = {}
}

variable "region" {
  type        = string
  description = "AWS region of the host, its ECR repositories and the webhook secret"
}

variable "images" {
  type = object({
    prometheus   = string
    alertmanager = string
    grafana      = string
  })
  description = "ECR digests of tripadvisor/prometheus, tripadvisor/alertmanager and tripadvisor/grafana. Null skips the monitoring host."
  default     = null
}

variable "app_subnet_id" {
  type        = string
  description = "Primary app private subnet for the monitoring host"
}

variable "security_group_id" {
  type        = string
  description = "Security group attached to the monitoring host, null while images is null"
}

variable "vpc_id" {
  type        = string
  description = "VPC of this deployment. Only its instances become scrape targets."
}

variable "was_service" {
  type = object({
    cluster = string
    service = string
  })
  description = "Names of the ECS cluster and service whose tasks become the was scrape targets, null without a WAS"
  default     = null
}

variable "alertmanager_webhook_url" {
  type        = string
  description = "URL Alertmanager posts alerts to. Alertmanager runs only with both this and alertmanager_webhook_secret."
  default     = null
}

variable "alertmanager_webhook_secret" {
  type = object({
    name = string
    key  = string
  })
  description = "Secrets Manager JSON secret and its key holding the webhook bearer token. The host reads it at every Alertmanager start."
  default     = null
}

variable "grafana_root_url" {
  type        = string
  description = "Public URL of Grafana behind the ALB. Publishes port 3000 on every interface instead of loopback. Null keeps loopback only."
  default     = null
}

variable "cadvisor" {
  type = map(object({
    image   = string
    port    = number
    options = string
    args    = string
  }))
  description = "cAdvisor unit of the monitoring host, keyed \"cadvisor\". Empty runs none."
  default     = {}
  nullable    = false
}
