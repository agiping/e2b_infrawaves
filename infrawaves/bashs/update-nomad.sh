#!/bin/bash

# 获取第一个IP地址
FIRST_IP=$(hostname -I | awk '{print $1}')

# 检查是否成功获取到IP
if [ -z "$FIRST_IP" ]; then
    echo "Error: Failed to get IP address from hostname -I"
    exit 1
fi

echo "Updating Nomad configuration with IP: $FIRST_IP"

# 备份原配置文件
cp /opt/nomad/config/default.hcl /opt/nomad/config/default.hcl.bak

# 使用sed更新advertise部分
sed -i "/advertise {/,/}/s/http = \".*\"/http = \"$FIRST_IP\"/" /opt/nomad/config/default.hcl
sed -i "/advertise {/,/}/s/rpc  = \".*\"/rpc  = \"$FIRST_IP\"/" /opt/nomad/config/default.hcl
sed -i "/advertise {/,/}/s/serf = \".*\"/serf = \"$FIRST_IP\"/" /opt/nomad/config/default.hcl

echo "Nomad configuration updated successfully"
