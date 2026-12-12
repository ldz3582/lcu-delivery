#!/usr/bin/env bash
# ============================================================
# 轻量健康巡检：容器 / 健康检查 / 磁盘 / 内存，异常时可选推送到企业微信机器人
#
# 为什么要有：2C2G 单机没有监控，磁盘写满或内存打爆时，表现是「小程序突然全线报错」，
# 等你发现已经过去几小时。这个脚本 5 分钟跑一次，出事第一时间知道。
#
# 用法：
#   ./monitor.sh                                  # 只打印结果，退出码 0=正常 1=异常
#   WECOM_WEBHOOK=https://qyapi.weixin.qq.com/... ./monitor.sh     # 异常时推送
#
# crontab（每 5 分钟，只在异常时写日志）：
#   */5 * * * * cd /opt/lcu && ./monitor.sh >> ./data/monitor.log 2>&1 || true
# ============================================================
set -uo pipefail

APP_DIR="${APP_DIR:-$(cd "$(dirname "$0")" && pwd)}"
COMPOSE="${COMPOSE:-docker compose}"
HEALTH_URL="${HEALTH_URL:-http://127.0.0.1/health}"
DISK_MAX="${DISK_MAX:-85}"        # 根分区使用率告警阈值（%）
MEM_MIN_MB="${MEM_MIN_MB:-120}"   # 可用内存下限（MB）
WECOM_WEBHOOK="${WECOM_WEBHOOK:-}"

cd "$APP_DIR" 2>/dev/null || true

problems=()
add() { problems+=("$1"); }

# ---- 1. 容器是否都在跑 ----
for svc in mysql redis api web; do
  line="$($COMPOSE ps --format '{{.Service}} {{.State}}' 2>/dev/null | awk -v s="$svc" '$1==s{print $2; exit}')"
  if [ -z "$line" ]; then
    add "容器 $svc 不存在（compose 未起？）"
  elif [ "$line" != "running" ]; then
    add "容器 $svc 状态 = $line"
  fi
done

# ---- 2. 健康检查 ----
code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$HEALTH_URL" 2>/dev/null || echo 000)"
[ "$code" = "200" ] || add "健康检查 $HEALTH_URL 返回 $code"

# ---- 3. 磁盘 ----
disk="$(df -P / 2>/dev/null | awk 'NR==2{gsub("%","",$5); print $5}')"
if [ -n "$disk" ] && [ "$disk" -ge "$DISK_MAX" ] 2>/dev/null; then
  add "根分区使用 ${disk}%（阈值 ${DISK_MAX}%）"
fi

# ---- 4. 可用内存 ----
if [ -r /proc/meminfo ]; then
  avail="$(awk '/^MemAvailable:/{print int($2/1024)}' /proc/meminfo)"
  if [ -n "$avail" ] && [ "$avail" -lt "$MEM_MIN_MB" ] 2>/dev/null; then
    add "可用内存仅 ${avail}MB（阈值 ${MEM_MIN_MB}MB）"
  fi
fi

# ---- 汇总 ----
NOW="$(date '+%F %T')"
if [ "${#problems[@]}" -eq 0 ]; then
  echo "[$NOW] OK 容器正常 / 健康检查 200 / 磁盘 ${disk:-?}% / 可用内存 ${avail:-?}MB"
  exit 0
fi

echo "[$NOW] 异常 ${#problems[@]} 项："
for p in "${problems[@]}"; do echo "  - $p"; done

if [ -n "$WECOM_WEBHOOK" ]; then
  # 企业微信机器人：content 需要合法 JSON，这里用 sed 转义换行
  body="[$NOW] lcu 巡检异常："
  for p in "${problems[@]}"; do body="$body\\n- $p"; done
  curl -s -X POST "$WECOM_WEBHOOK" \
    -H 'Content-Type: application/json' \
    -d "{\"msgtype\":\"text\",\"text\":{\"content\":\"$body\"}}" >/dev/null 2>&1 \
    || echo "（告警推送失败，不影响巡检结果）"
fi

exit 1
