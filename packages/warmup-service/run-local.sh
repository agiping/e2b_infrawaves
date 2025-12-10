#!/bin/bash

# 本地运行 Warmup Service 的脚本

set -e

# 检查 .env 文件
if [ ! -f .env ]; then
    echo "错误: .env 文件不存在"
    echo "请创建 .env 文件并配置："
    echo ""
    echo "cat > .env << 'EOF'"
    echo "E2B_API_URL=\"http://10.128.115.118:3000\""
    echo "E2B_API_KEY=\"your-api-key\""
    echo "REDIS_URL=redis://10.128.115.119:6379"
    echo "WARMUP_TEMPLATES=base:5"
    echo "WARMUP_DEFAULT_POOL_SIZE=10"
    echo "WARMUP_KEEP_ALIVE_DURATION=1h"
    echo "WARMUP_REFRESH_INTERVAL=5m"
    echo "WARMUP_REPLENISH_INTERVAL=30s"
    echo "WARMUP_SERVICE_LISTEN_ADDRESS=:8080"
    echo "EOF"
    exit 1
fi

# 加载环境变量（移除注释和空行）
export $(cat .env | grep -v '^#' | grep -v '^$' | xargs)

# 检查必需的环境变量
if [ -z "$E2B_API_KEY" ]; then
    echo "错误: E2B_API_KEY 未设置"
    echo "请在 .env 文件中设置 E2B_API_KEY"
    exit 1
fi

if [ -z "$WARMUP_TEMPLATES" ]; then
    echo "错误: WARMUP_TEMPLATES 未设置"
    echo "请在 .env 文件中设置 WARMUP_TEMPLATES"
    exit 1
fi

if [ -z "$REDIS_URL" ] && [ -z "$REDIS_CLUSTER_URL" ]; then
    echo "错误: REDIS_URL 或 REDIS_CLUSTER_URL 未设置"
    echo "请在 .env 文件中设置 Redis 连接"
    exit 1
fi

echo "启动 Warmup Service..."
echo "配置的模板: $WARMUP_TEMPLATES"
echo "Redis URL: ${REDIS_URL:-$REDIS_CLUSTER_URL}"
echo "E2B API URL: ${E2B_API_URL:-https://api.e2b.dev}"
echo ""

# 运行服务
go run cmd/server/main.go

