#!/bin/bash

# 包装脚本：解决 NFS 文件系统权限问题
# 通过 stdin 方式运行 k6，并将所有输出保存到日志文件

set -e

SCRIPT_FILE="$1"
shift  # 移除第一个参数，剩下的都是环境变量和参数

# 获取脚本所在目录的绝对路径
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# 获取脚本文件的绝对路径
if [ "${SCRIPT_FILE#/}" != "$SCRIPT_FILE" ]; then
  # 已经是绝对路径
  SCRIPT_FILE_ABS="$SCRIPT_FILE"
else
  # 相对路径，转换为绝对路径
  SCRIPT_FILE_ABS="$SCRIPT_DIR/$SCRIPT_FILE"
fi

if [ ! -f "$SCRIPT_FILE_ABS" ]; then
  echo "错误: 文件不存在: $SCRIPT_FILE_ABS"
  exit 1
fi

cd "$SCRIPT_DIR"

# 直接使用 /tmp 目录保存结果
RESULTS_DIR="/tmp/e2b-load-test-results"

# 确保最终结果目录存在
mkdir -p "$RESULTS_DIR" 2>/dev/null || {
  echo "错误: 无法创建结果目录: $RESULTS_DIR"
  exit 1
}

# 设置目录权限为 777，确保可以写入
chmod 777 "$RESULTS_DIR" 2>/dev/null || true

# 验证目录可写
if [ ! -w "$RESULTS_DIR" ]; then
  echo "错误: 结果目录不可写: $RESULTS_DIR"
  exit 1
fi

# 生成日志文件名（包含时间戳）
TIMESTAMP=$(date +"%Y-%m-%dT%H-%M-%S")
SCRIPT_NAME=$(basename "$SCRIPT_FILE" .js)
LOG_FILE="$RESULTS_DIR/${SCRIPT_NAME}-${TIMESTAMP}.log"
JSON_FILE="$RESULTS_DIR/${SCRIPT_NAME}-summary-${TIMESTAMP}.json"
CSV_FILE="$RESULTS_DIR/${SCRIPT_NAME}-data-${TIMESTAMP}.csv"

echo "运行 k6 测试..."
echo "完整日志将保存到: $LOG_FILE"
echo "JSON 摘要将提取到: $JSON_FILE"
echo "CSV 数据将提取到: $CSV_FILE"
echo ""

# 运行 k6，将所有输出（stdout和stderr）重定向到日志文件
# 在终端显示时过滤掉：
# - JSON 摘要标记（JSON 仍会保存到日志文件中）
# - k6 的文件保存错误信息（我们通过日志提取，不依赖 k6 直接写文件）
cat "$SCRIPT_FILE_ABS" | k6 run - --env OUTPUT_DIR="$RESULTS_DIR" "$@" 2>&1 | \
    tee "$LOG_FILE" | \
    grep -vE "(failed to handle the end-of-test summary|Could not save some summary information|could not open.*concurrent-create-summary|no such file or directory.*summary)" | \
    grep -vE "level=error.*summary"
K6_EXIT_CODE=${PIPESTATUS[0]}

# 等待文件写入完成
sleep 1

# 检查 k6 是否直接写入了 JSON 文件（不再从日志提取）
JSON_FILE_PATTERN="$RESULTS_DIR/concurrent-create-summary-*.json"
EXISTING_JSON=$(ls -1t $JSON_FILE_PATTERN 2>/dev/null | head -1)

if [ -n "$EXISTING_JSON" ] && [ -f "$EXISTING_JSON" ] && jq empty "$EXISTING_JSON" 2>/dev/null; then
    # k6 已经成功写入了 JSON 文件
    cp "$EXISTING_JSON" "$JSON_FILE" 2>/dev/null || mv "$EXISTING_JSON" "$JSON_FILE" 2>/dev/null
fi

# 静默提取 CSV 数据并生成时间表格
# 处理 SANDBOX_RECORD（创建记录）
if grep -q "SANDBOX_RECORD:" "$LOG_FILE"; then
    # 提取所有 SANDBOX_RECORD 行，解析 JSON（需要处理转义的JSON和尾部文本）
    # 日志格式: time="..." level=info msg="SANDBOX_RECORD:{\"key\":\"value\"}" source=console
    grep "SANDBOX_RECORD:" "$LOG_FILE" | sed 's/.*SANDBOX_RECORD://; s/"}.*$/"} /; s/\\"/"/g' | \
        jq -r '[.sandboxId,.createDuration,.readyDuration,.totalDuration,.success,.error,.timestamp] | @csv' 2>/dev/null > "${CSV_FILE}.tmp"
    
    if [ -s "${CSV_FILE}.tmp" ]; then
        # 添加 CSV 头部
        echo "sandboxId,createDuration,readyDuration,totalDuration,success,error,timestamp" > "$CSV_FILE"
        cat "${CSV_FILE}.tmp" >> "$CSV_FILE"
        rm -f "${CSV_FILE}.tmp"
        
        # 生成并显示时间表格
        echo ""
        echo "======================================"
        echo "Sandbox 耗时详情"
        echo "======================================"
        
        # 提取数据并排序，然后格式化成表格（同样处理转义的JSON）
        grep "SANDBOX_RECORD:" "$LOG_FILE" | sed 's/.*SANDBOX_RECORD://; s/"}.*$/"} /; s/\\"/"/g' | \
        jq -r '[.sandboxId, .createDuration, .readyDuration, .totalDuration, .success, .error] | @tsv' 2>/dev/null | \
        sort -t$'\t' -k4 -n | \
        awk -F'\t' '
        function center_num(num, width) {
            str = sprintf("%.0f", num)
            len = length(str)
            pad = int((width - len) / 2)
            return sprintf("%*s%s%*s", pad, "", str, width - len - pad, "")
        }
        BEGIN {
            # 表头左对齐，数据居中对齐（考虑中文字符显示宽度）
            printf "%-22s %-14s %-14s %-14s\n", "Sandbox ID", "创建耗时(ms)", "就绪耗时(ms)", "总耗时(ms)"
            printf "%-22s %14s %14s %14s\n", "----------------------", "--------------", "--------------", "--------------"
        }
        {
            id = substr($1, 1, 22)
            create = $2 + 0
            ready = $3 + 0
            total = $4 + 0
            # 数据居中对齐
            printf "%-22s %14s %14s %14s\n", id, center_num(create, 14), center_num(ready, 14), center_num(total, 14)
        }
        END {
            printf "%-22s %14s %14s %14s\n", "----------------------", "--------------", "--------------", "--------------"
        }'
        
        echo ""
    fi
fi

# 处理 DELETE_RECORD（删除记录）
if grep -q "DELETE_RECORD:" "$LOG_FILE"; then
    # 提取所有 DELETE_RECORD 行，解析 JSON
    grep "DELETE_RECORD:" "$LOG_FILE" | sed 's/.*DELETE_RECORD://; s/"}.*$/"} /; s/\\"/"/g' | \
        jq -r '[.sandboxId,.deleteDuration,.success,.httpStatus,.error,.timestamp] | @csv' 2>/dev/null > "${CSV_FILE}.tmp"
    
    if [ -s "${CSV_FILE}.tmp" ]; then
        # 添加 CSV 头部
        echo "sandboxId,deleteDuration,success,httpStatus,error,timestamp" > "$CSV_FILE"
        cat "${CSV_FILE}.tmp" >> "$CSV_FILE"
        rm -f "${CSV_FILE}.tmp"
        
        # 生成并显示删除耗时表格
        echo ""
        echo "======================================"
        echo "Sandbox 删除耗时详情"
        echo "======================================"
        
        # 提取数据并排序，然后格式化成表格
        grep "DELETE_RECORD:" "$LOG_FILE" | sed 's/.*DELETE_RECORD://; s/"}.*$/"} /; s/\\"/"/g' | \
        jq -r '[.sandboxId, .deleteDuration, .success, .httpStatus, .error] | @tsv' 2>/dev/null | \
        sort -t$'\t' -k2 -n | \
        awk -F'\t' '
        function center_num(num, width) {
            str = sprintf("%.0f", num)
            len = length(str)
            pad = int((width - len) / 2)
            return sprintf("%*s%s%*s", pad, "", str, width - len - pad, "")
        }
        function center_str(str, width) {
            len = length(str)
            pad = int((width - len) / 2)
            return sprintf("%*s%s%*s", pad, "", str, width - len - pad, "")
        }
        BEGIN {
            printf "%-22s %-14s %-8s %-10s\n", "Sandbox ID", "删除耗时(ms)", "状态", "HTTP状态"
            printf "%-22s %14s %8s %10s\n", "----------------------", "--------------", "--------", "----------"
        }
        {
            id = substr($1, 1, 22)
            duration = $2 + 0
            success = $3 == "true" ? "成功" : "失败"
            httpStatus = $4 != "null" ? $4 : "-"
            # 数据居中对齐
            printf "%-22s %14s %8s %10s\n", id, center_num(duration, 14), center_str(success, 8), center_str(httpStatus, 10)
        }
        END {
            printf "%-22s %14s %8s %10s\n", "----------------------", "--------------", "--------", "----------"
        }'
        
        echo ""
    fi
fi

# 只在有文件生成时输出简洁信息
if [ -f "$JSON_FILE" ] && [ -s "$JSON_FILE" ] || [ -f "$CSV_FILE" ] && [ -s "$CSV_FILE" ]; then
    echo "结果文件已保存到: $RESULTS_DIR"
    [ -f "$JSON_FILE" ] && [ -s "$JSON_FILE" ] && echo "  - JSON: $(basename "$JSON_FILE")"
    [ -f "$CSV_FILE" ] && [ -s "$CSV_FILE" ] && echo "  - CSV: $(basename "$CSV_FILE")"
fi

exit $K6_EXIT_CODE
