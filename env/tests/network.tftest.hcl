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
      output.primary_public_subnet_id == output.primary.public_subnet_id &&
      output.primary.app_subnet_id == aws_subnet.app["apne2-az1"].id &&
      output.primary.data_subnet_id == aws_subnet.data["apne2-az1"].id &&
      output.scale_out.availability_zone_id == "apne2-az2" &&
      output.scale_out.app_subnet_id == aws_subnet.app["apne2-az2"].id &&
      output.storage_placement.data_subnet_id == output.primary.data_subnet_id &&
      output.storage_placement.data_subnet_availability_zone == output.primary.data_subnet_availability_zone &&
      output.app_placement.primary_subnet_id == output.primary.app_subnet_id &&
      output.app_placement.scale_out_subnet_id == output.scale_out.app_subnet_id
    )
    error_message = "Baseline workloads must use the first AZ and app scale-out must target the second AZ."
  }

  # 의존과 삭제 순서는 테스트에서 값으로 드러나지 않아 출력의 depends_on을 소스에서 확인한다. 주석 처리된 의존은 세지 않는다.
  assert {
    condition = alltrue([
      for output_name, resources in {
        primary_public_subnet_id = ["aws_route.public_default", "aws_route_table_association.public"]
        app_placement            = ["aws_route.app_default", "aws_route_table_association.app"]
        storage_placement        = ["aws_route.data_default", "aws_route_table_association.data", "aws_vpc_security_group_ingress_rule.nat_app"]
        } : toset(regexall("aws_[a-z_]+[.][a-z_]+", try(regex(
          "(?s)\noutput \"${output_name}\" \\{.*?\n  depends_on = \\[(.*?)\\]\n\\}",
          replace(replace(file("${path.module}/outputs.tf"), "\r\n", "\n"), "/(?s:/[*].*?[*]/)|(#|//)[^\n]*/", "")
      )[0], ""))) == toset(resources)
    ])
    error_message = "The placement outputs must wait for the routes and route table associations, so a destroy removes the ECS service and the hosts before their NAT path."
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
      ]) &&
      aws_route.data_default.destination_cidr_block == "0.0.0.0/0" &&
      aws_route.data_default.route_table_id == aws_route_table.data.id &&
      aws_route.data_default.network_interface_id == aws_instance.nat.primary_network_interface_id
    )
    error_message = "The private app and data subnets must use the single shared NAT instance."
  }

  assert {
    condition = (
      length(aws_vpc_security_group_ingress_rule.nat_app) == 8 &&
      toset([for rule in aws_vpc_security_group_ingress_rule.nat_app : rule.cidr_ipv4]) == toset(concat(
        [for subnet in aws_subnet.app : subnet.cidr_block], [for subnet in aws_subnet.data : subnet.cidr_block]
      )) &&
      alltrue([
        for rule in aws_vpc_security_group_ingress_rule.nat_app :
        rule.ip_protocol == "tcp" &&
        rule.from_port == rule.to_port && contains([80, 443], rule.from_port)
      ]) &&
      alltrue([for subnet in concat(values(aws_subnet.app), values(aws_subnet.data)) : strcontains(aws_instance.nat.user_data, subnet.cidr_block)])
    )
    error_message = "The NAT instance must only accept and translate web traffic from the private app and data subnets."
  }
}
