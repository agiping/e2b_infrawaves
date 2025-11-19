#!/bin/bash

# 获取第一个IP地址
FIRST_IP=$(hostname -I | awk '{print $1}')

# 检查是否成功获取到IP
if [ -z "$FIRST_IP" ]; then
    echo "Error: Failed to get IP address from hostname -I"
    exit 1
fi

echo "Updating Consul configuration with IP: $FIRST_IP"

# 备份原配置文件
cp /opt/consul/config/default.json /opt/consul/config/default.json.bak

# 使用sed更新advertise_addr和bind_addr
sed -i "s/\"advertise_addr\": \".*\"/\"advertise_addr\": \"$FIRST_IP\"/" /opt/consul/config/default.json
sed -i "s/\"bind_addr\": \".*\"/\"bind_addr\": \"$FIRST_IP\"/" /opt/consul/config/default.json

echo "Consul configuration updated successfully"
