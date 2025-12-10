#!/bin/bash

# Warmup Service 启动脚本

set -e

# 检查 .env 文件
if [ ! -f .env ]; then
    echo "错误: .env 文件不存在"
    echo "请复制 env.example 文件并配置："
    echo "  cp env.example .env"
    echo "  # 然后编辑 .env 文件，设置 E2B_API_KEY 等配置"
    exit 1
fi

# 加载环境变量
export $(cat .env | grep -v '^#' | xargs)

# 检查必需的环境变量
if [ -z "$E2B_API_KEY" ]; then
    echo "错误: E2B_API_KEY 未设置"
    echo "请在 .env 文件中设置 E2B_API_KEY"
    exit 1
fi

# WARMUP_TEMPLATES 现在是可选的，可以通过 API 动态添加
if [ -n "$WARMUP_TEMPLATES" ]; then
    echo "配置的模板: $WARMUP_TEMPLATES"
else
    echo "未配置模板，可通过 API 动态添加"
fi

echo "启动 Warmup Service..."

# 切换到项目根目录（因为构建上下文是 ../..）
cd ../..

# 启动服务（从项目根目录运行）
docker-compose -f packages/warmup-service/docker-compose.yml up -d --build

echo ""
echo "服务已启动！"
echo ""
echo "查看日志: docker-compose -f packages/warmup-service/docker-compose.yml logs -f warmup-service"
echo "查看状态: docker-compose -f packages/warmup-service/docker-compose.yml ps"
echo "健康检查: curl http://localhost:8080/health"
echo "停止服务: docker-compose -f packages/warmup-service/docker-compose.yml down"

