mock_provider "aws" {
  mock_data "aws_ssm_parameter" {
    defaults = { value = "ami-0123456789abcdef0" }
  }
  mock_data "aws_ami" {
    defaults = { id = "ami-0123456789abcdef0" }
  }
}

variables {
  account_id = "123456789012"
  vpc_id     = "vpc-0123456789abcdef0"
}

override_data {
  target = data.aws_subnet.tier["app"]
  values = { cidr_block = "10.42.16.0/24", id = "subnet-0123456789abcdef0" }
}
override_data {
  target = data.aws_subnet.tier["data"]
  values = { cidr_block = "10.42.32.0/24", id = "subnet-0123456789abcdef1" }
}

run "private_disposable_hosts" {
  command = plan
  assert {
    condition = length(aws_instance.test) == 2 && alltrue([
      for node in aws_instance.test : !node.associate_public_ip_address &&
      node.metadata_options[0].http_tokens == "required" &&
      node.instance_initiated_shutdown_behavior == "terminate" &&
      node.root_block_device[0].encrypted && node.root_block_device[0].delete_on_termination
    ])
    error_message = "Both hosts must be private, use IMDSv2 and delete encrypted volumes on termination."
  }
  assert {
    condition = alltrue(flatten([
      for name, group in aws_security_group.tier : [
        for rule in group.ingress : one(rule.cidr_blocks) == "${local.ip[local.peer[name]]}/32"
      ]
    ]))
    error_message = "Ingress must only allow the other host."
  }
  assert {
    condition = length(aws_security_group.tier["data"].egress) == 1 && alltrue([
      for rule in aws_security_group.tier["data"].egress :
      rule.from_port == 8088 && rule.to_port == 8088 && one(rule.cidr_blocks) == "10.42.16.220/32"
    ])
    error_message = "Data must only fetch images from the private builder."
  }
}
