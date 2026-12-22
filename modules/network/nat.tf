data "aws_ssm_parameter" "nat_ami" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

locals {
  nat_ports = toset(["80", "443"])
  # app 규칙의 기존 키를 유지해 SG 규칙이 다시 만들어지지 않게 data 대역에만 접두사를 붙인다.
  nat_cidrs = merge(local.app_cidrs, { for zone_id, cidr in local.data_cidrs : "data-${zone_id}" => cidr })
  nat_ingress = {
    for rule in setproduct(keys(local.nat_cidrs), local.nat_ports) :
    "${rule[0]}-${rule[1]}" => { cidr = local.nat_cidrs[rule[0]], port = tonumber(rule[1]) }
  }
}

resource "aws_security_group" "nat" {
  name_prefix = "${var.name}-nat-"
  description = "HTTP and HTTPS forwarding for the private app subnets"
  vpc_id      = aws_vpc.this.id

  tags = merge(var.tags, { Name = "${var.name}-nat" })
}

resource "aws_vpc_security_group_ingress_rule" "nat_app" {
  for_each = local.nat_ingress

  security_group_id = aws_security_group.nat.id
  cidr_ipv4         = each.value.cidr
  ip_protocol       = "tcp"
  from_port         = each.value.port
  to_port           = each.value.port
}

resource "aws_vpc_security_group_egress_rule" "nat_web" {
  for_each = local.nat_ports

  security_group_id = aws_security_group.nat.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = tonumber(each.key)
  to_port           = tonumber(each.key)
}

resource "aws_instance" "nat" {
  ami                         = data.aws_ssm_parameter.nat_ami.value
  instance_type               = "t3.micro"
  subnet_id                   = aws_subnet.public[local.primary_zone_id].id
  associate_public_ip_address = true
  source_dest_check           = false
  vpc_security_group_ids      = [aws_security_group.nat.id]
  user_data = replace(templatefile("${path.module}/nat-user-data.sh", {
    source_cidrs = join(" ", values(local.nat_cidrs))
  }), "\r\n", "\n")
  user_data_replace_on_change = true

  metadata_options {
    http_tokens = "required"
  }

  root_block_device {
    encrypted   = true
    volume_type = "gp3"
  }

  tags = merge(var.tags, { Name = "${var.name}-nat" })

  # 첫 부팅에서 패키지를 설치하므로 public 경로와 SG 규칙을 먼저 만든다.
  depends_on = [
    aws_route.public_default,
    aws_route_table_association.public,
    aws_vpc_security_group_ingress_rule.nat_app,
    aws_vpc_security_group_egress_rule.nat_web,
  ]
}

resource "aws_route" "app_default" {
  for_each = aws_route_table.app

  route_table_id         = each.value.id
  destination_cidr_block = "0.0.0.0/0"
  network_interface_id   = aws_instance.nat.primary_network_interface_id
}

# Data 서브넷의 호스트도 패키지 · 이미지 · AWS API를 NAT로 받는다.
resource "aws_route" "data_default" {
  route_table_id         = aws_route_table.data.id
  destination_cidr_block = "0.0.0.0/0"
  network_interface_id   = aws_instance.nat.primary_network_interface_id
}
