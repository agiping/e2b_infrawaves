#!/bin/bash
# 一键删除所有Sandbox脚本（并发版本，快速）

set -e

# 加载配置文件（如果存在）
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ -f "$SCRIPT_DIR/test-config.sh" ]; then
  source "$SCRIPT_DIR/test-config.sh"
fi

# 支持多种环境变量名和命令行参数
API_BASE_URL="${1:-${E2B_API_URL:-${API_BASE_URL:-http://localhost:3000}}}"
API_KEY="${2:-${E2B_API_KEY:-${API_KEY:-}}}"
CONCURRENT="${3:-20}"  # 默认20并发

if [ -z "$API_KEY" ]; then
  echo "错误: 需要提供 API_KEY"
  echo ""
  echo "用法:"
  echo "  方式1: 使用配置文件"
  echo "    source test-config.sh && ./delete-all-sandboxes.sh"
  echo ""
  echo "  方式2: 命令行参数"
  echo "    ./delete-all-sandboxes.sh [API_BASE_URL] [API_KEY] [并发数]"
  echo ""
  echo "  方式3: 环境变量"
  echo "    E2B_API_URL=xxx E2B_API_KEY=xxx ./delete-all-sandboxes.sh"
  echo ""
  exit 1
fi

echo "=========================================="
echo "一键删除所有 Sandbox"
echo "=========================================="
echo "API 地址: $API_BASE_URL"
echo "并发数: $CONCURRENT"
echo "开始时间: $(date)"
echo "=========================================="
echo ""

# 检查必要的工具
if ! command -v jq &> /dev/null; then
  echo "错误: 需要安装 jq 工具"
  echo "安装: sudo apt-get install jq 或 sudo yum install jq"
  exit 1
fi

# 获取所有Sandbox
echo "正在获取 Sandbox 列表..."
SANDBOXES_JSON=$(curl -s -X GET \
  -H "Content-Type: application/json" \
  -H "X-API-Key: $API_KEY" \
  "$API_BASE_URL/sandboxes" 2>/dev/null || echo "")

if [ -z "$SANDBOXES_JSON" ]; then
  echo "错误: 无法连接到API或获取数据失败"
  exit 1
fi

# 解析Sandbox数量 - API可能返回数组或 {data: [...]} 格式
SANDBOX_COUNT=$(echo "$SANDBOXES_JSON" | jq -r 'if type == "array" then length else (.data // [] | length) end' 2>/dev/null || echo "0")

if [ "$SANDBOX_COUNT" = "0" ] || [ -z "$SANDBOX_COUNT" ] || [ "$SANDBOX_COUNT" = "null" ]; then
  echo "✓ 没有找到 Sandbox，无需删除"
  exit 0
fi

echo "找到 $SANDBOX_COUNT 个 Sandbox"
echo ""

# 询问确认
read -p "确定要删除所有 $SANDBOX_COUNT 个 Sandbox 吗? (y/N): " -n 1 -r
echo
if [[ ! $REPLY =~ ^[Yy]$ ]]; then
  echo "已取消"
  exit 0
fi

echo ""
echo "开始删除（并发数: $CONCURRENT）..."
echo ""

# 提取所有Sandbox ID - 支持数组或 {data: [...]} 格式
SANDBOX_IDS=$(echo "$SANDBOXES_JSON" | jq -r 'if type == "array" then .[] else (.data // []) end | .sandboxID // .id' 2>/dev/null | grep -v null)

if [ -z "$SANDBOX_IDS" ]; then
  echo "无法解析 Sandbox ID"
  exit 1
fi

# 删除函数
delete_sandbox() {
  local sandbox_id="$1"
  if [ -z "$sandbox_id" ] || [ "$sandbox_id" = "null" ]; then
    return 1
  fi
  
  local http_code=$(curl -s -o /dev/null -w "%{http_code}" -X DELETE \
    -H "Content-Type: application/json" \
    -H "X-API-Key: $API_KEY" \
    "$API_BASE_URL/sandboxes/$sandbox_id" 2>/dev/null || echo "000")
  
  if [ "$http_code" = "204" ] || [ "$http_code" = "200" ] || [ "$http_code" = "404" ]; then
    echo "✓ $sandbox_id"
    return 0
  else
    echo "✗ $sandbox_id (HTTP $http_code)" >&2
    return 1
  fi
}

export -f delete_sandbox
export API_BASE_URL API_KEY

# 使用xargs实现并发删除（简单可靠）
if command -v xargs &> /dev/null; then
  echo "$SANDBOX_IDS" | xargs -n 1 -P "$CONCURRENT" -I {} bash -c 'delete_sandbox "{}"'
else
  # 如果没有xargs，使用顺序删除
  echo "警告: 未找到 xargs，使用顺序删除（较慢）"
  while IFS= read -r sandbox_id; do
    delete_sandbox "$sandbox_id"
    sleep 0.1
  done <<< "$SANDBOX_IDS"
fi

echo ""
echo "正在验证删除结果..."
sleep 2

# 重新获取列表验证
FINAL_JSON=$(curl -s -X GET \
  -H "Content-Type: application/json" \
  -H "X-API-Key: $API_KEY" \
  "$API_BASE_URL/sandboxes" 2>/dev/null || echo "")
FINAL_COUNT=$(echo "$FINAL_JSON" | jq -r 'if type == "array" then length else (.data // [] | length) end' 2>/dev/null || echo "0")

if [ "$FINAL_COUNT" = "null" ] || [ -z "$FINAL_COUNT" ]; then
  FINAL_COUNT=0
fi

DELETED_COUNT=$((SANDBOX_COUNT - FINAL_COUNT))
FAILED_COUNT=$FINAL_COUNT

echo ""
echo "=========================================="
echo "删除完成"
echo "=========================================="
echo "原始数量: $SANDBOX_COUNT 个"
echo "成功删除: $DELETED_COUNT 个"
echo "剩余数量: $FAILED_COUNT 个"
echo "结束时间: $(date)"
echo ""

if [ "$FAILED_COUNT" -gt 0 ]; then
  echo "提示: 仍有 $FAILED_COUNT 个 Sandbox 未删除，可以再次运行此脚本清理"
fi
