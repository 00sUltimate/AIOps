#!/bin/bash
set -euo pipefail

dnf install -y iptables-services
systemctl enable --now iptables

interface=$(ip -4 route show default | awk 'NR == 1 { print $5 }')
test -n "$interface"

iptables -P FORWARD DROP
iptables -F FORWARD
iptables -A FORWARD -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT

for cidr in ${source_cidrs}; do
  iptables -A FORWARD -s "$cidr" -o "$interface" -p tcp \
    -m multiport --dports 80,443 -m conntrack --ctstate NEW -j ACCEPT

  if ! iptables -t nat -C POSTROUTING -s "$cidr" -o "$interface" -j MASQUERADE; then
    iptables -t nat -A POSTROUTING -s "$cidr" -o "$interface" -j MASQUERADE
  fi
done

iptables-save > /etc/sysconfig/iptables
printf '%s\n' 'net.ipv4.ip_forward = 1' > /etc/sysctl.d/99-aiops-nat.conf
sysctl -p /etc/sysctl.d/99-aiops-nat.conf
