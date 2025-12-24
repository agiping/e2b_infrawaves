#!/bin/bash

set -e

. ./test-config.sh

# 支持多种环境变量名
API_BASE_URL="${E2B_API_URL:-${API_BASE_URL:-http://localhost:3000}}"
API_KEY="${E2B_API_KEY:-${API_KEY:-}}"
TEMPLATE_ID="${TEMPLATE_ID:-base}"
OUTPUT_DIR="./results"
mkdir -p "$OUTPUT_DIR"

echo "=========================================="
echo "E2B 系统压测 - 完整测试套件"
echo "=========================================="
echo "API 地址: $API_BASE_URL"
echo "模板 ID: $TEMPLATE_ID"
echo "开始时间: $(date)"
echo "=========================================="
echo ""

check_tool() {
  if ! command -v "$1" &> /dev/null; then
    echo "错误: 未找到 $1，请先安装"
    return 1
  fi
}

if check_tool k6; then
  HAS_K6=true
else
  HAS_K6=false
  echo "错误: 需要安装 k6"
  exit 1
fi

SCENARIO="${1:-all}"

run_k6_concurrent_create() {
  echo ""
  echo ">>> 运行 k6 并发创建 Sandbox 压测..."
  # 从环境变量读取并发数量，默认10
  CONCURRENT_COUNT="${CONCURRENT_COUNT:-${VUS:-10}}"
  echo "    场景: 并发创建${CONCURRENT_COUNT}个sandbox，统计每个sandbox起来的时间分布"
  if [ -z "$API_KEY" ]; then
    echo "错误: 需要 E2B_API_KEY 或 API_KEY"
    return 1
  fi
  if [ -f "./run-k6.sh" ]; then
    ./run-k6.sh k6-concurrent-create.js \
      --env E2B_API_URL="$API_BASE_URL" \
      --env API_BASE_URL="$API_BASE_URL" \
      --env E2B_API_KEY="$API_KEY" \
      --env API_KEY="$API_KEY" \
      --env TEMPLATE_ID="$TEMPLATE_ID" \
      --env CONCURRENT_COUNT="$CONCURRENT_COUNT" \
      --env VUS="$CONCURRENT_COUNT"
  else
    cat k6-concurrent-create.js | k6 run - \
      --env E2B_API_URL="$API_BASE_URL" \
      --env API_BASE_URL="$API_BASE_URL" \
      --env E2B_API_KEY="$API_KEY" \
      --env API_KEY="$API_KEY" \
      --env TEMPLATE_ID="$TEMPLATE_ID" \
      --env CONCURRENT_COUNT="$CONCURRENT_COUNT" \
      --env VUS="$CONCURRENT_COUNT"
  fi
}


run_k6_quick_delete_all() {
  echo ""
  echo ">>> 运行 k6 一键删除所有 Sandbox 压测..."
  # 从环境变量读取配置
  CONCURRENT_COUNT="${CONCURRENT_COUNT:-${VUS:-50}}"
  CREATE_COUNT="${CREATE_COUNT:-0}"  # 如果需要先创建sandbox，设置这个变量
  
  if [ "$CREATE_COUNT" -gt 0 ]; then
    echo "    场景: 创建 ${CREATE_COUNT} 个 Sandbox 后，一次性删除（删除并发数: ${CONCURRENT_COUNT}）"
  else
    echo "    场景: 快速并发删除所有现有sandbox（并发数: ${CONCURRENT_COUNT}），测试一键删除功能"
  fi
  
  if [ -z "$API_KEY" ]; then
    echo "错误: 需要 E2B_API_KEY 或 API_KEY"
    return 1
  fi
  if [ -f "./run-k6.sh" ]; then
    ./run-k6.sh k6-quick-delete-all.js \
      --env E2B_API_URL="$API_BASE_URL" \
      --env API_BASE_URL="$API_BASE_URL" \
      --env E2B_API_KEY="$API_KEY" \
      --env API_KEY="$API_KEY" \
      --env CONCURRENT_COUNT="$CONCURRENT_COUNT" \
      --env VUS="$CONCURRENT_COUNT" \
      --env CREATE_COUNT="$CREATE_COUNT" \
      --env TEMPLATE_ID="$TEMPLATE_ID"
  else
    cat k6-quick-delete-all.js | k6 run - \
      --env E2B_API_URL="$API_BASE_URL" \
      --env API_BASE_URL="$API_BASE_URL" \
      --env E2B_API_KEY="$API_KEY" \
      --env API_KEY="$API_KEY" \
      --env CONCURRENT_COUNT="$CONCURRENT_COUNT" \
      --env VUS="$CONCURRENT_COUNT" \
      --env CREATE_COUNT="$CREATE_COUNT" \
      --env TEMPLATE_ID="$TEMPLATE_ID"
  fi
}

run_k6_stress_100_sandboxes() {
  echo ""
  echo ">>> 运行 k6 Sandbox流量压力测试..."
  # 从环境变量读取配置
  SANDBOX_COUNT="${SANDBOX_COUNT:-${CREATE_COUNT:-100}}"
  TRAFFIC_VUS="${TRAFFIC_VUS:-${VUS:-100}}"
  TRAFFIC_DURATION="${TRAFFIC_DURATION:-3m}"
  echo "    场景: 创建${SANDBOX_COUNT}个sandbox，同时给它们发流量（并发数: ${TRAFFIC_VUS}，持续: ${TRAFFIC_DURATION})"
  if [ -z "$API_KEY" ]; then
    echo "错误: 需要 E2B_API_KEY 或 API_KEY"
    return 1
  fi
  if [ -f "./run-k6.sh" ]; then
    ./run-k6.sh k6-stress-100-sandboxes.js \
      --env E2B_API_URL="$API_BASE_URL" \
      --env API_BASE_URL="$API_BASE_URL" \
      --env E2B_API_KEY="$API_KEY" \
      --env API_KEY="$API_KEY" \
      --env TEMPLATE_ID="$TEMPLATE_ID" \
      --env SANDBOX_COUNT="$SANDBOX_COUNT" \
      --env CREATE_COUNT="$SANDBOX_COUNT" \
      --env TRAFFIC_VUS="$TRAFFIC_VUS" \
      --env VUS="$TRAFFIC_VUS" \
      --env TRAFFIC_DURATION="$TRAFFIC_DURATION"
  else
    cat k6-stress-100-sandboxes.js | k6 run - \
      --env E2B_API_URL="$API_BASE_URL" \
      --env API_BASE_URL="$API_BASE_URL" \
      --env E2B_API_KEY="$API_KEY" \
      --env API_KEY="$API_KEY" \
      --env TEMPLATE_ID="$TEMPLATE_ID" \
      --env SANDBOX_COUNT="$SANDBOX_COUNT" \
      --env CREATE_COUNT="$SANDBOX_COUNT" \
      --env TRAFFIC_VUS="$TRAFFIC_VUS" \
      --env VUS="$TRAFFIC_VUS" \
      --env TRAFFIC_DURATION="$TRAFFIC_DURATION"
  fi
}

case "$SCENARIO" in
  concurrent-create)
    if [ "$HAS_K6" = true ]; then
      run_k6_concurrent_create
    else
      echo "错误: 需要 k6 来运行并发创建测试"
      exit 1
    fi
    ;;
  quick-delete-all)
    if [ "$HAS_K6" = true ]; then
      run_k6_quick_delete_all
    else
      echo "错误: 需要 k6 来运行一键删除测试"
      exit 1
    fi
    ;;
  stress-100)
    if [ "$HAS_K6" = true ]; then
      run_k6_stress_100_sandboxes
    else
      echo "错误: 需要 k6 来运行流量压力测试"
      exit 1
    fi
    ;;
  all|*)
    echo "运行所有压测场景..."
    echo ""
    
    if [ "$HAS_K6" = true ]; then
      if [ -z "$API_KEY" ]; then
        echo "错误: 需要 E2B_API_KEY 或 API_KEY 来运行测试"
        exit 1
      fi
      
      echo "场景1: 并发创建 Sandbox"
      run_k6_concurrent_create
      sleep 5
      
      echo ""
      echo "场景2: 一键删除所有 Sandbox"
      run_k6_quick_delete_all
      sleep 5
      
      echo ""
      echo "场景3: 创建 Sandbox 后同时发送流量"
      run_k6_stress_100_sandboxes
    fi
    ;;
esac

echo ""
echo "=========================================="
echo "所有测试完成"
echo "结束时间: $(date)"
echo "=========================================="
echo ""
echo "结果文件保存在: /tmp/e2b-load-test-results"
echo "查看结果: ls -lh /tmp/e2b-load-test-results/"
echo ""

