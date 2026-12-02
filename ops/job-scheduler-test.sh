#!/usr/bin/env bash
# ============================================================
# 定时任务实测：不是手工调接口，而是造出「已到期」的数据，
# 等 @Scheduled 自己跑，验证任务真的在工作。
#
#   J1 未支付超时关单   OrderTimeoutJob.closeUnpaid
#      → 订单应转「已取消」，库存应被归还
#   J2 商家接单超时退款 OrderTimeoutJob.cancelAcceptTimeout
#      → 订单应退款 + 生成售后工单
#   J3 T+N 结算入账     SettleJob
#      → 结算单入钱包（已在 finance 用例覆盖，此处验证「时间到期自动跑」）
#
# 超时时间通过把 created_at / paid_at 改成过去实现，不用真等。
#
# 另有一项「批量任务异常隔离」的回归结论记录在此：
#   OrderTimeoutJob.closeExpired 曾带 @Transactional，任意一单抛异常会让整批回滚。
#   实测（用 CHECK 约束强制某单更新失败）：3 条订单中 1 条失败 → 3 条全部停留在
#   status=0，且后续扫描也关不掉（除非重启）。
#   修复：移除外层事务 + 循环内逐单 try/catch。修复后同一实验：
#     坏单 status=0（被约束卡住），另 2 条正常关闭 status=60；
#     移除约束后坏单被下一轮自动补关 → status=60。
#   回归方式：给 orders 加 CHECK (NOT (status=60 AND cancel_reason='TRIGGER_FAIL'))，
#   造 3 单并把中间一单标记为 TRIGGER_FAIL，观察另两单是否仍能关闭。
# 用法：BASE=http://127.0.0.1:8082 ./job-scheduler-test.sh
# ============================================================
set -uo pipefail

BASE="${BASE:-http://127.0.0.1:8082}"
PY="${PY:-python3}"
ADMIN_PASSWORD="${ADMIN_PASSWORD:-Admin@123456}"
RUN_ID="${RUN_ID:-$(date +%H%M%S)}"
TMPD="${TMPD:-/tmp}"
MYSQL="${MYSQL:-mysql}"
DB_HOST="${DB_HOST:-127.0.0.1}"; DB_PORT="${DB_PORT:-3307}"
DB_USER="${DB_USER:-lcu}"; DB_PASS="${DB_PASS:-lcu123456}"; DB_NAME="${DB_NAME:-lcu_delivery}"
# 任务扫描周期：OrderTimeoutJob 60s，SettleJob 300s
WAIT_JOB="${WAIT_JOB:-90}"

PASS=0; FAIL=0
declare -a FAILED
step() { printf '\n\033[1;36m▶ %s\033[0m\n' "$1"; }
ok()   { PASS=$((PASS+1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); FAILED+=("$1"); printf '  \033[31m✗\033[0m %s\n' "$1"; }
skp()  { printf '  \033[33m-\033[0m %s\n' "$1"; }

post() { curl -s -X POST "$BASE$1" -H 'Content-Type: application/json' ${2:+-H "Authorization: Bearer $2"} -d "${3:-{\}}"; }
get()  { curl -s "$BASE$1" ${2:+-H "Authorization: Bearer $2"}; }
tok()  { "$PY" -c "import sys,json;print((json.load(sys.stdin).get('data') or {}).get('token',''))"; }
sql()  { "$MYSQL" --no-defaults -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" -p"$DB_PASS" -N "$DB_NAME" -e "$1" 2>/dev/null; }

UT=$(post /api/auth/mock-login "" "{\"openid\":\"job-$RUN_ID\",\"role\":\"USER\"}" | tok)
MT=$(post /api/auth/mock-login "" '{"openid":"mock_merchant","role":"MERCHANT"}' | tok)
AID=$(post /api/addresses "$UT" "{\"campus\":1,\"detail\":\"定时任务测试$RUN_ID\",\"lng\":116.019555,\"lat\":36.428891,\"isDefault\":1}" | "$PY" -c "
import sys,json
try: print((json.load(sys.stdin).get('data') or {}).get('id',''))
except Exception: print('')")

echo "==============================================="
echo " 定时任务实测  RUN_ID=$RUN_ID  等待 ${WAIT_JOB}s"
echo "==============================================="

# ================================================================
step "J1. 未支付超时 → 自动关单 + 归还库存"
# ----------------------------------------------------------------
O1=$(post /api/orders "$UT" "{\"shopId\":1,\"addressId\":$AID,\"items\":[{\"productId\":2,\"qty\":2}]}" | "$PY" -c "
import sys,json
try: print((json.load(sys.stdin).get('data') or {}).get('orderId',''))
except Exception: print('')")
if [ -n "$O1" ] && [ "$O1" != "None" ]; then
  STOCK_BEFORE=$(sql "SELECT stock FROM product WHERE id=2;")
  # 把支付截止时间改成已过期
  sql "UPDATE orders SET pay_expire_at = DATE_SUB(NOW(), INTERVAL 5 MINUTE) WHERE id=$O1;"
  echo "  订单 $O1 已置为支付超时（库内 stock=$STOCK_BEFORE）"
  echo "  等待扫描任务（最多 ${WAIT_JOB}s）..."
  CLOSED=0
  for i in $(seq 1 "$WAIT_JOB"); do
    sleep 1
    S=$(sql "SELECT status FROM orders WHERE id=$O1;")
    if [ "$S" = "60" ]; then CLOSED=1; echo "  在第 ${i}s 被自动关闭"; break; fi
  done
  STOCK_AFTER=$(sql "SELECT stock FROM product WHERE id=2;")
  if [ "$CLOSED" = "1" ]; then
    ok "J1 未支付订单被自动关闭（status=60 已取消）"
    if [ "${STOCK_AFTER:-0}" -gt "${STOCK_BEFORE:-0}" ]; then
      ok "J1 库存已归还：$STOCK_BEFORE → $STOCK_AFTER"
    else
      bad "J1 库存未归还：$STOCK_BEFORE → $STOCK_AFTER"
    fi
  else
    bad "J1 ${WAIT_JOB}s 内未被关闭（当前 status=$(sql "SELECT status FROM orders WHERE id=$O1;")）"
  fi
else
  skp "J1 下单失败（库存不足？）"
fi

# ================================================================
step "J2. 商家接单超时 → 自动退款 + 建售后工单"
# ----------------------------------------------------------------
O2=$(post /api/orders "$UT" "{\"shopId\":1,\"addressId\":$AID,\"items\":[{\"productId\":2,\"qty\":1}]}" | "$PY" -c "
import sys,json
try: print((json.load(sys.stdin).get('data') or {}).get('orderId',''))
except Exception: print('')")
if [ -n "$O2" ] && [ "$O2" != "None" ]; then
  post /api/pay/prepay "$UT" "{\"orderId\":$O2}" >/dev/null
  post /api/pay/mock-pay "$UT" "{\"orderId\":$O2}" >/dev/null
  # 已支付，但把 paid_at 改到很早以前，超过 accept_timeout_minutes(默认10)
  sql "UPDATE orders SET paid_at = DATE_SUB(NOW(), INTERVAL 30 MINUTE) WHERE id=$O2;"
  echo "  订单 $O2 已支付但接单超时，等待自动退款..."
  HANDLED=0
  for i in $(seq 1 "$WAIT_JOB"); do
    sleep 1
    S=$(sql "SELECT status FROM orders WHERE id=$O2;")
    if [ "$S" = "80" ] || [ "$S" = "60" ]; then HANDLED=1; echo "  在第 ${i}s 被处理为 status=$S"; break; fi
  done
  REFUNDS=$(sql "SELECT COUNT(*) FROM refund WHERE order_id=$O2 AND status=1;")
  AS_CNT=$(sql "SELECT COUNT(*) FROM after_sale WHERE order_id=$O2;")
  if [ "$HANDLED" = "1" ]; then
    ok "J2 接单超时订单被自动处理"
    if [ "${REFUNDS:-0}" -ge 1 ]; then ok "J2 已生成退款记录 $REFUNDS 条"; else bad "J2 未生成退款记录"; fi
    if [ "${AS_CNT:-0}" -ge 1 ]; then ok "J2 已自动建售后工单 $AS_CNT 条"; else bad "J2 未建售后工单"; fi
  else
    bad "J2 ${WAIT_JOB}s 内未处理（status=$(sql "SELECT status FROM orders WHERE id=$O2;")）"
  fi
else
  skp "J2 下单失败"
fi

# ================================================================
step "J3. T+N 结算 → 到期后自动入钱包"
# ----------------------------------------------------------------
O3=$(post /api/orders "$UT" "{\"shopId\":1,\"addressId\":$AID,\"items\":[{\"productId\":2,\"qty\":2}]}" | "$PY" -c "
import sys,json
try: print((json.load(sys.stdin).get('data') or {}).get('orderId',''))
except Exception: print('')")
RT=$(post /api/auth/mock-login "" '{"openid":"mock_rider","role":"RIDER"}' | tok)
if [ -n "$O3" ] && [ "$O3" != "None" ]; then
  post /api/pay/prepay "$UT" "{\"orderId\":$O3}" >/dev/null
  post /api/pay/mock-pay "$UT" "{\"orderId\":$O3}" >/dev/null
  post "/api/merchant/orders/$O3/accept" "$MT" '{}' >/dev/null
  post "/api/merchant/orders/$O3/ready" "$MT" '{}' >/dev/null
  post "/api/rider/orders/$O3/grab" "$RT" '{}' >/dev/null
  post "/api/rider/orders/$O3/pickup" "$RT" '{"photo":"https://e.com/p.jpg"}' >/dev/null
  post "/api/rider/orders/$O3/deliver" "$RT" '{"photo":"https://e.com/d.jpg"}' >/dev/null
  SID=$(sql "SELECT id FROM settlement WHERE order_id=$O3 LIMIT 1;")
  if [ -n "$SID" ]; then
    # 结算单 created_at 拨到冻结期之前，让 dueList 命中
    sql "UPDATE settlement SET created_at = DATE_SUB(NOW(), INTERVAL 5 DAY) WHERE id=$SID;"
    BAL0=$(get /api/merchant/wallet "$MT" | "$PY" -c "
import sys,json;print((json.load(sys.stdin).get('data') or {}).get('balance',0))")
    echo "  结算单 $SID 已置为到期（钱包余额=$BAL0），等待 SettleJob（最长 300s）..."
    SETTLED=0
    for i in $(seq 1 300); do
      sleep 1
      S=$(sql "SELECT status FROM settlement WHERE id=$SID;")
      if [ "$S" = "1" ]; then SETTLED=1; echo "  在第 ${i}s 被结算"; break; fi
    done
    BAL1=$(get /api/merchant/wallet "$MT" | "$PY" -c "
import sys,json;print((json.load(sys.stdin).get('data') or {}).get('balance',0))")
    if [ "$SETTLED" = "1" ]; then
      ok "J3 SettleJob 自动结算（status=1），钱包 $BAL0 → $BAL1"
    else
      bad "J3 300s 内未结算（status=$(sql "SELECT status FROM settlement WHERE id=$SID;")）"
    fi
  else
    skp "J3 未生成结算单"
  fi
else
  skp "J3 下单失败"
fi

echo
echo "==============================================="
printf " 结果: \033[32m通过 %d\033[0m  \033[31m失败 %d\033[0m\n" "$PASS" "$FAIL"
if [ "$FAIL" -gt 0 ]; then
  printf "\n\033[31m失败清单:\033[0m\n"
  for f in "${FAILED[@]}"; do echo "  - $f"; done
fi
printf '===============================================\n'
[ "$FAIL" -eq 0 ] && exit 0 || exit 1
