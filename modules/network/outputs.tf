output "data_route_table_id" {
  description = "Private data route table for gateway endpoints"
  value       = aws_route_table.data.id
}

output "vpc_id" {
  description = "ID of the project VPC"
  value       = aws_vpc.this.id
}

output "vpc_cidr" {
  description = "IPv4 network of the project VPC"
  value       = aws_vpc.this.cidr_block
}

output "public_subnet_ids" {
  description = "Public subnet IDs keyed by Availability Zone ID"
  value       = { for zone_id, subnet in aws_subnet.public : zone_id => subnet.id }
}

output "app_subnet_ids" {
  description = "Private application subnet IDs keyed by Availability Zone ID"
  value       = { for zone_id, subnet in aws_subnet.app : zone_id => subnet.id }
}

output "data_subnet_ids" {
  description = "Private data subnet IDs keyed by Availability Zone ID"
  value       = { for zone_id, subnet in aws_subnet.data : zone_id => subnet.id }
}

output "primary" {
  description = "Availability Zone and subnets for baseline workloads"
  value = {
    availability_zone_id          = local.primary_zone_id
    public_subnet_id              = aws_subnet.public[local.primary_zone_id].id
    app_subnet_id                 = aws_subnet.app[local.primary_zone_id].id
    data_subnet_id                = aws_subnet.data[local.primary_zone_id].id
    data_subnet_availability_zone = aws_subnet.data[local.primary_zone_id].availability_zone
  }
}

output "scale_out" {
  description = "Secondary Availability Zone and private app subnet reserved for additional app instances"
  value = {
    availability_zone_id = local.scale_out_zone_id
    app_subnet_id        = aws_subnet.app[local.scale_out_zone_id].id
  }
}
