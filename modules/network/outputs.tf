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

output "primary_public_subnet_id" {
  description = "Primary public subnet once its Internet gateway route is ready for host bootstrap"
  value       = aws_subnet.public[local.primary_zone_id].id

  depends_on = [aws_route.public_default, aws_route_table_association.public]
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

# Storage 호스트는 첫 부팅에서 NAT로 패키지를 받으므로 data 경로와 NAT 규칙 뒤에 만든다.
# primary에 depends_on을 걸면 이를 읽는 다른 모듈의 data source가 apply까지 미뤄지므로 따로 둔다.
output "storage_placement" {
  description = "Primary data subnet for the storage hosts, available once the data subnets route through the NAT instance"
  value = {
    data_subnet_id                = aws_subnet.data[local.primary_zone_id].id
    data_subnet_availability_zone = aws_subnet.data[local.primary_zone_id].availability_zone
  }

  depends_on = [
    aws_route.data_default,
    aws_route_table_association.data,
    aws_vpc_security_group_ingress_rule.nat_app,
  ]
}

# ECS 에이전트는 NAT로 API에 닿아야 태스크 정지를 보고한다. 경로가 먼저 지워지면 서비스 삭제가 DRAINING에서 멈춘다.
output "app_placement" {
  description = "Private app subnets for the ECS runtime and monitoring host, available once they route through the NAT instance"
  value = {
    primary_subnet_id   = aws_subnet.app[local.primary_zone_id].id
    scale_out_subnet_id = aws_subnet.app[local.scale_out_zone_id].id
  }

  depends_on = [aws_route.app_default, aws_route_table_association.app]
}

output "scale_out" {
  description = "Secondary Availability Zone and private app subnet reserved for additional app instances"
  value = {
    availability_zone_id = local.scale_out_zone_id
    app_subnet_id        = aws_subnet.app[local.scale_out_zone_id].id
  }
}
