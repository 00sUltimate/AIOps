mock_provider "aws" {}

variables {
  name                  = "aiops"
  availability_zone_ids = ["apne2-az2", "apne2-az1"]
}

run "network_with_shared_nat" {
  module {
    source = "../modules/network"
  }

  assert {
    condition = (
      aws_subnet.public["apne2-az1"].cidr_block == "10.42.0.0/24" &&
      aws_subnet.public["apne2-az2"].cidr_block == "10.42.1.0/24" &&
      aws_subnet.app["apne2-az1"].cidr_block == "10.42.16.0/24" &&
      aws_subnet.app["apne2-az2"].cidr_block == "10.42.17.0/24" &&
      aws_subnet.data["apne2-az1"].cidr_block == "10.42.32.0/24" &&
      aws_subnet.data["apne2-az2"].cidr_block == "10.42.33.0/24"
    )
    error_message = "The three subnet tiers must have separate address ranges in both zones."
  }

  assert {
    condition = (
      aws_route.public_default.gateway_id == aws_internet_gateway.this.id &&
      alltrue([for association in aws_route_table_association.public : association.route_table_id == aws_route_table.public.id]) &&
      alltrue([for association in aws_route_table_association.data : association.route_table_id == aws_route_table.data.id])
    )
    error_message = "Public subnets must use the Internet Gateway route table and data subnets must use their separate route table."
  }

  assert {
    condition = (
      output.primary.availability_zone_id == "apne2-az1" &&
      output.primary.public_subnet_id == aws_subnet.public["apne2-az1"].id &&
      output.primary.app_subnet_id == aws_subnet.app["apne2-az1"].id &&
      output.primary.data_subnet_id == aws_subnet.data["apne2-az1"].id &&
      output.scale_out.availability_zone_id == "apne2-az2" &&
      output.scale_out.app_subnet_id == aws_subnet.app["apne2-az2"].id
    )
    error_message = "Baseline workloads must use the first AZ and app scale-out must target the second AZ."
  }

  assert {
    condition = (
      aws_instance.nat.subnet_id == output.primary.public_subnet_id &&
      aws_instance.nat.associate_public_ip_address &&
      !aws_instance.nat.source_dest_check &&
      length(aws_route.app_default) == 2 &&
      alltrue([
        for zone, route in aws_route.app_default : route.destination_cidr_block == "0.0.0.0/0" &&
        route.route_table_id == aws_route_table_association.app[zone].route_table_id &&
        route.network_interface_id == aws_instance.nat.primary_network_interface_id
      ])
    )
    error_message = "Both private app subnets must use the single shared NAT instance."
  }

  assert {
    condition = (
      length(aws_vpc_security_group_ingress_rule.nat_app) == 4 &&
      alltrue([
        for rule in aws_vpc_security_group_ingress_rule.nat_app :
        contains([for subnet in aws_subnet.app : subnet.cidr_block], rule.cidr_ipv4) &&
        rule.ip_protocol == "tcp" &&
        rule.from_port == rule.to_port && contains([80, 443], rule.from_port)
      ])
    )
    error_message = "The NAT instance must only accept web traffic from the private app subnets."
  }
}
