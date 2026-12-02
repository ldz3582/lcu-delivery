#!/usr/bin/env bash
# ============================================================
# 资金链路并发一致性测试
#
# 背景：单线程冒烟测试测不出并发缺陷。曾实测「同一用户并发领券」
#       12 次能领到 9~11 张（check-then-act + 缺唯一索引），
#       这类问题只在并发下暴露，且会直接造成资金损失。
#
# 覆盖：
#   C1 同一订单并发支付   —— 订单只推进一次、payment 只一条
#   C2 同一余额并发提现   —— 不得超额提现，余额+冻结守恒
#   C3 同一结算单并发结算 —— 不得重复入账（商家/骑手各只加一次）
#   C4 同一订单并发退款   —— 退款不超过实付
#
# 用法：BASE=http://127.0.0.1:8082 ./concurrency-test.sh
#      N=12 控制并发数
# ============================================================
set -uo pipefail

BASE="${BASE:-http://127.0.0.1:8082}"
PY="${PY:-python3}"
ADMIN_PASSWORD="${ADMIN_PASSWORD:-Admin@123456}"
RUN_ID="${RUN_ID:-$(date +%H%M%S)}"
N="${N:-12}"
TMPD="${TMPD:-/tmp}"; mkdir -p "$TMPD" 2>/dev/null || TMPD="."
MYSQL="${MYSQL:-mysql}"

PASS=0; FAIL=0
declare -a FAILED
step() { printf '\n\033[1;36m▶ %s\033[0m\n' "$1"; }
ok()   { PASS=$((PASS+1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); FAILED+=("$1"); printf '  \033[31m✗\033[0m %s\n' "$1"; }
skp()  { printf '  \033[33m-\033[0m %s\n' "$1"; }

post() { curl -s -X POST "$BASE$1" -H 'Content-Type: application/json' ${2:+-H "Authorization: Bearer $2"} -d "${3:-{\}}"; }
get()  { curl -s "$BASE$1" ${2:+-H "Authorization: Bearer $2"}; }
code_of() { "$PY" -c "import sys,json
try: print(json.load(sys.stdin).get('code'))
except Exception: print('ERR')"; }
tok() { "$PY" -c "import sys,json;print((json.load(sys.stdin).get('data') or {}).get('token',''))"; }
num() { "$PY" -c "import sys,json
try:
  d=json.load(sys.stdin).get('data') or {}
  print(d.get('$1',0))
except Exception: print(0)"; }

AT=$(post /api/admin/login "" "{\"username\":\"admin\",\"password\":\"$ADMIN_PASSWORD\"}" | tok)
MT=$(post /api/auth/mock-login "" '{"openid":"mock_merchant","role":"MERCHANT"}' | tok)
RT=$(post /api/auth/mock-login "" '{"openid":"mock_rider","role":"RIDER"}' | tok)

echo "==============================================="
echo " 资金链路并发测试  RUN_ID=$RUN_ID  并发=$N"
echo "==============================================="

# 每个用例用独立新用户，避免互相干扰
new_user() {
  post /api/auth/mock-login "" "{\"openid\":\"cc-$1-$RUN_ID-$RANDOM\",\"role\":\"USER\"}" | tok
}
new_addr() {
  post /api/addresses "$1" "{\"campus\":1,\"detail\":\"并发测试$RUN_ID\",\"lng\":116.019555,\"lat\":36.428891,\"isDefault\":1}" | "$PY" -c "
import sys,json
try: print((json.load(sys.stdin).get('data') or {}).get('id',''))
except Exception: print('')"
}

# ================================================================
step "C1. 同一订单并发支付"
# ----------------------------------------------------------------
U1=$(new_user pay); A1=$(new_addr "$U1")
O1=$(post /api/orders "$U1" "{\"shopId\":1,\"addressId\":$A1,\"items\":[{\"productId\":2,\"qty\":2}]}" | "$PY" -c "
import sys,json
try: print((json.load(sys.stdin).get('data') or {}).get('orderId',''))
except Exception: print('')")
if [ -n "$O1" ] && [ "$O1" != "None" ]; then
  post /api/pay/prepay "$U1" "{\"orderId\":$O1}" >/dev/null
  for i in $(seq 1 "$N"); do
    post /api/pay/mock-pay "$U1" "{\"orderId\":$O1}" > "$TMPD/c1-$i.json" &
  done
  wait
  ST=$(get "/api/orders/$O1" "$U1" | "$PY" -c "
import sys,json;print((json.load(sys.stdin).get('data') or {}).get('status',''))")
  LOGCNT=$("$MYSQL" --no-defaults -h 127.0.0.1 -P 3307 -u lcu -plcu123456 -N lcu_delivery -e \
    "SELECT COUNT(*) FROM order_status_log WHERE order_id=$O1 AND remark LIKE '%支付成功%';" 2>/dev/null || echo "?")
  PAYCNT=$("$MYSQL" --no-defaults -h 127.0.0.1 -P 3307 -u lcu -plcu123456 -N lcu_delivery -e \
    "SELECT COUNT(*) FROM payment WHERE order_id=$O1 AND status=1;" 2>/dev/null || echo "?")
  if [ "$ST" = "10" ] && [ "$LOGCNT" = "1" ] && [ "$PAYCNT" = "1" ]; then
    ok "并发支付后：状态=$ST、支付日志=$LOGCNT、payment=$PAYCNT（均唯一）"
  else
    bad "并发支付副作用异常：状态=$ST 支付日志=$LOGCNT payment=$PAYCNT"
  fi
else
  skp "C1 下单失败（可能库存不足）"
fi

# ================================================================
step "C2. 同一余额并发提现（不得超额）"
# ----------------------------------------------------------------
W0=$(get /api/merchant/wallet "$MT" | "$PY" -c "
import sys,json;d=(json.load(sys.stdin).get('data') or {});print(d.get('balance',0),d.get('frozen',0))")
B0=$(echo "$W0" | cut -d' ' -f1); F0=$(echo "$W0" | cut -d' ' -f2)
TOT0=$((B0 + F0))
if [ "$B0" -ge 1000 ]; then
  # 余额充足时并发提 1000×N：成功次数不得超过余额可支撑的次数
  for i in $(seq 1 "$N"); do
    post /api/merchant/withdrawals "$MT" '{"amount":1000}' > "$TMPD/c2-$i.json" &
  done
  wait
  SUCC=0
  for i in $(seq 1 "$N"); do c=$(code_of < "$TMPD/c2-$i.json"); [ "$c" = "0" ] && SUCC=$((SUCC+1)); done
  W1=$(get /api/merchant/wallet "$MT" | "$PY" -c "
import sys,json;d=(json.load(sys.stdin).get('data') or {});print(d.get('balance',0),d.get('frozen',0))")
  B1=$(echo "$W1" | cut -d' ' -f1); F1=$(echo "$W1" | cut -d' ' -f2)
  TOT1=$((B1 + F1))
  MAXOK=$(( TOT0 / 1000 ))
  if [ "$SUCC" -le "$MAXOK" ] && [ "$TOT1" -eq "$TOT0" ] && [ "$B1" -ge 0 ] && [ "$F1" -ge 0 ]; then
    ok "并发提现成功 $SUCC 次（上限 $MAXOK），余额+冻结守恒 $TOT0→$TOT1"
  else
    bad "并发提现异常：成功$SUCC/上限$MAXOK，资金 $TOT0→$TOT1，余额=$B1 冻结=$F1"
  fi
else
  skp "C2 商家余额不足 1000，跳过"
fi

# ================================================================
step "C3. 同一结算单并发结算（不得重复入账）"
# ----------------------------------------------------------------
# 造一张待结算单
U3=$(new_user settle); A3=$(new_addr "$U3")
O3=$(post /api/orders "$U3" "{\"shopId\":1,\"addressId\":$A3,\"items\":[{\"productId\":2,\"qty\":2}]}" | "$PY" -c "
import sys,json
try: print((json.load(sys.stdin).get('data') or {}).get('orderId',''))
except Exception: print('')")
if [ -n "$O3" ] && [ "$O3" != "None" ]; then
  post /api/pay/prepay "$U3" "{\"orderId\":$O3}" >/dev/null
  post /api/pay/mock-pay "$U3" "{\"orderId\":$O3}" >/dev/null
  post "/api/merchant/orders/$O3/accept" "$MT" '{}' >/dev/null
  post "/api/merchant/orders/$O3/ready" "$MT" '{}' >/dev/null
  post "/api/rider/orders/$O3/grab" "$RT" '{}' >/dev/null
  post "/api/rider/orders/$O3/pickup" "$RT" '{"photo":"https://e.com/p.jpg"}' >/dev/null
  post "/api/rider/orders/$O3/deliver" "$RT" '{"photo":"https://e.com/d.jpg"}' >/dev/null
  SID=$(get '/api/admin/settlements?page=1&size=100' "$AT" | "$PY" -c "
import sys,json
d=json.load(sys.stdin)['data']
lst=d['list'] if isinstance(d,dict) else d
s=next((x for x in lst if str(x.get('orderId'))=='$O3'), None)
print(s['id'] if s else '')")
  if [ -n "$SID" ]; then
    INFO=$(get '/api/admin/settlements?page=1&size=100' "$AT" | "$PY" -c "
import sys,json
d=json.load(sys.stdin)['data']
lst=d['list'] if isinstance(d,dict) else d
s=next(x for x in lst if x['id']==$SID)
print(s.get('shopIncome',0), s.get('riderIncome',0))")
    SI=$(echo "$INFO" | cut -d' ' -f1); RI=$(echo "$INFO" | cut -d' ' -f2)
    MB0=$(get /api/merchant/wallet "$MT" | num balance)
    RB0=$(get /api/rider/wallet "$RT" | num balance)
    for i in $(seq 1 "$N"); do
      post "/api/admin/settlements/$SID/settle" "$AT" '{}' > "$TMPD/c3-$i.json" &
    done
    wait
    MB1=$(get /api/merchant/wallet "$MT" | num balance)
    RB1=$(get /api/rider/wallet "$RT" | num balance)
    if [ "$((MB1-MB0))" -eq "$SI" ] && [ "$((RB1-RB0))" -eq "$RI" ]; then
      ok "并发结算后商家+$((MB1-MB0))（应$SI）、骑手+$((RB1-RB0))（应$RI），无重复入账"
    else
      bad "并发结算重复入账：商家+$((MB1-MB0))(应$SI) 骑手+$((RB1-RB0))(应$RI)"
    fi
  else
    skp "C3 未生成结算单"
  fi
else
  skp "C3 下单失败"
fi

# ================================================================
step "C4. 同一订单并发退款（不超过实付）"
# ----------------------------------------------------------------
U4=$(new_user refund); A4=$(new_addr "$U4")
O4=$(post /api/orders "$U4" "{\"shopId\":1,\"addressId\":$A4,\"items\":[{\"productId\":2,\"qty\":2}]}" | "$PY" -c "
import sys,json
try: print((json.load(sys.stdin).get('data') or {}).get('orderId',''))
except Exception: print('')")
if [ -n "$O4" ] && [ "$O4" != "None" ]; then
  PAID=$(get "/api/orders/$O4" "$U4" | num payAmount)
  post /api/pay/prepay "$U4" "{\"orderId\":$O4}" >/dev/null
  post /api/pay/mock-pay "$U4" "{\"orderId\":$O4}" >/dev/null
  for i in $(seq 1 "$N"); do
    post /api/pay/refund "$U4" "{\"orderId\":$O4,\"reason\":\"并发退款\"}" > "$TMPD/c4-$i.json" &
  done
  wait
  REFUND_SUM=$("$MYSQL" --no-defaults -h 127.0.0.1 -P 3307 -u lcu -plcu123456 -N lcu_delivery -e \
    "SELECT COALESCE(SUM(amount),0) FROM refund WHERE order_id=$O4 AND status=1;" 2>/dev/null || echo -1)
  if [ "$REFUND_SUM" -le "$PAID" ]; then
    ok "并发退款总额 $REFUND_SUM ≤ 实付 $PAID（未超额）"
  else
    bad "并发退款总额 $REFUND_SUM > 实付 $PAID（超额退款！）"
  fi
else
  skp "C4 下单失败"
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
