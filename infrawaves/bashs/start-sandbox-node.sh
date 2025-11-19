#!/usr/bin/env bash


# This script is meant to be run in the User Data of each EC2 Instance while it's booting. The script uses the
# run-nomad and run-consul scripts to configure and start Nomad and Consul in client mode. Note that this script
# assumes it's running in an AMI built from the Packer template in examples/nomad-consul-ami/nomad-consul.json.

set -euo pipefail


# Set timestamp format
PS4='[\D{%Y-%m-%d %H:%M:%S}] '
# Enable command tracing
set -x

# Send the log output from this script to user-data.log, syslog, and the console
# Inspired by https://alestic.com/2010/12/ec2-user-data-output/
exec > >(tee /var/log/user-data.log | logger -t user-data -s 2>/dev/console) 2>&1

ulimit -n 1048576
export GOMAXPROCS='nproc'

sudo tee -a /etc/sysctl.conf <<EOF
# Increase the maximum number of socket connections
net.core.somaxconn = 65535

# Increase the maximum number of backlogged connections
net.core.netdev_max_backlog = 65535

# Increase maximum number of TCP sockets
net.ipv4.tcp_max_syn_backlog = 65535
EOF
sudo sysctl -p

export VOLCENGINE_REGISTRY="mp-bp-cn-shanghai.cr.volces.com"
export VOLCENGINE_USERNAME="crrobot@infrawaves"
export VOLCENGINE_PASSWORD="Fikypjfqobu2"
mkdir -p /root/docker
cat <<EOF >/root/docker/config.json
{
    "auths": {
        "${VOLCENGINE_REGISTRY}": {
            "username": "${VOLCENGINE_USERNAME}",
            "password": "${VOLCENGINE_PASSWORD}",
            "auth": "$(echo -n ${VOLCENGINE_USERNAME}:${VOLCENGINE_PASSWORD} | base64)"
        }
    }
}
EOF

mkdir -p /etc/systemd/resolved.conf.d/
touch /etc/systemd/resolved.conf.d/consul.conf
cat <<EOF >/etc/systemd/resolved.conf.d/consul.conf
[Resolve]
DNS=127.0.0.1:8600
DNSSEC=false
Domains=~consul
EOF
systemctl restart systemd-resolved


# These variables are passed in via Terraform template interpolation
/opt/consul/bin/run-consul.sh --client \
    --consul-token "d0ba2421-2e78-a365-13d7-14110c2e1990" \
    --cluster-tag-name "e2b-north" \
    --enable-gossip-encryption \
    --gossip-encryption-key "KnlmMBBQ1UQe2gGDCj2DtJ2X9ZkIxjuj7VhAlE8EzHk=" \
    --dns-request-token "d0ba2421-2e78-a365-13d7-14110c2e1990" &

/opt/nomad/bin/run-nomad.sh --client --consul-token "d0ba2421-2e78-a365-13d7-14110c2e1990" --node-pool "default" &
