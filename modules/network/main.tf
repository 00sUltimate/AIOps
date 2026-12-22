data "aws_availability_zones" "regional" {
  count = var.availability_zone_ids == null ? 1 : 0

  filter {
    name   = "zone-type"
    values = ["availability-zone"]
  }
}

locals {
  candidate_zone_ids = sort(var.availability_zone_ids != null ? var.availability_zone_ids : data.aws_availability_zones.regional[0].zone_ids)
  zone_ids           = slice(local.candidate_zone_ids, 0, min(2, length(local.candidate_zone_ids)))
  primary_zone_id    = local.zone_ids[0]
  scale_out_zone_id  = local.zone_ids[1]
  zones              = { for index, zone_id in local.zone_ids : zone_id => index }
  app_cidrs          = { for zone_id, index in local.zones : zone_id => cidrsubnet(var.vpc_cidr, 8, 16 + index) }
  data_cidrs         = { for zone_id, index in local.zones : zone_id => cidrsubnet(var.vpc_cidr, 8, 32 + index) }
}

resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = merge(var.tags, { Name = "${var.name}-vpc" })

  lifecycle {
    precondition {
      condition     = length(local.zone_ids) == 2
      error_message = "The AWS region must have at least two enabled Availability Zones."
    }
  }
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
  tags   = merge(var.tags, { Name = "${var.name}-igw" })
}
