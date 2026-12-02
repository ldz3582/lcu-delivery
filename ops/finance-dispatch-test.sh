#!/usr/bin/env bash
# ============================================================
# 资金与调度专项测试（补充 smoke-test.sh 未覆盖的路径）
#
# 覆盖 smoke-test.sh 第 22/27 步「跳过」或未断言的场景：
#   1. 规格 SKU 算价 / 不选规格被拒 / 按规格下单
#   2. T+N 结算入账（钱包余额 + 流水 + 幂等）
#   3. 智能派单（高峰窗口内派单 → 骑手确认 → 取送）
#   4. 提现（门槛校验 / 超额拦截 / 申请冻结 / 审核打款）
#
# 前置：需要 ops/sql/demo-sku.sql 已导入（提供规格商品），
#       否则第 1 组会跳过。
# 用法：
#   BASE=http://127.0.0.1:8082 ADMIN_PASSWORD=Admin@123456 ./finance-dispatch-test.sh
# ============================================================
set -uo pipefail

BASE="${BASE:-http://127.0.0.1:8082}"
PY="${PY:-python3}"
ADMIN_PASSWORD="${ADMIN_PASSWORD:-Admin@123456}"
PASS=0
FAIL=0

jq_get() { "$PY" -c "import sys,json;d=json.load(sys.stdin);print(eval('d'+sys.argv[1]))" "$1"; }
post() { curl -s -X POST "$BASE$1" -H 'Content-Type: application/json' ${2:+-H "Authorization: Bearer $2"} -d "$3"; }
put()  { curl -s -X PUT  "$BASE$1" -H 'Content-Type: application/json' ${2:+-H "Authorization: Bearer $2"} -d "$3"; }
get()  { curl -s "$BASE$1" -H "Authorization: Bearer $2"; }

step() { printf '\n\033[1;36m▶ %s\033[0m\n' "$1"; }
ok()   { PASS=$((PASS+1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  \033[31m✗\033[0m %s\n' "$1"; }
# 断言：$1=实际 $2=期望 $3=描述
eq()   { if [ "$1" = "$2" ]; then ok "$3 ($1)"; else bad "$3 期望 $2 实际 $1"; fi; }
ne()   { if [ "$1" != "$2" ]; then ok "$3 ($1)"; else bad "$3 期望不等于 $2"; fi; }

AT=$(post /api/admin/login "" "{\"username\":\"admin\",\"password\":\"$ADMIN_PASSWORD\"}" | jq_get "['data']['token']")
UT=$(post /api/auth/mock-login "" '{"openid":"mock_user","role":"USER"}' | jq_get "['data']['token']")
MT=$(post /api/auth/mock-login "" '{"openid":"mock_merchant","role":"MERCHANT"}' | jq_get "['data']['token']")
RT=$(post /api/auth/mock-login "" '{"openid":"mock_rider","role":"RIDER"}' | jq_get "['data']['token']")

# ---------------------------------------------------------------
step "1. 规格 SKU"
SKU_INFO=$(curl -s "$BASE/api/shops/1" -H "Authorization: Bearer $UT" | "$PY" -c "
import sys,json
d=json.load(sys.stdin)['data']
p=next((x for x in d['products'] if x.get('hasSku')==1 and x.get('skus')), None)
print(f\"{p['id']} {p['skus'][0]['id']} {p['skus'][0]['price']}\" if p else '')")

if [ -z "$SKU_INFO" ]; then
  echo "  .. 跳过：店铺 1 没有带规格商品（先导入 ops/sql/demo-sku.sql）"
else
  set -- $SKU_INFO
  PID=$1; SID=$2; SPRICE=$3
  GOODS=$(post /api/cart/calculate "$UT" "{\"shopId\":1,\"items\":[{\"productId\":$PID,\"skuId\":$SID,\"qty\":2}]}" | jq_get "['data']['goodsAmount']")
  eq "$GOODS" "$((SPRICE*2))" "按规格算价（$SPRICE x2）"
  R1=$(post /api/cart/calculate "$UT" "{\"shopId\":1,\"items\":[{\"productId\":$PID,\"qty\":2}]}" | jq_get "['code']")
  ne "$R1" "0" "不选规格被拒"
fi

# ---------------------------------------------------------------
step "2. T+N 结算入账"
# 找一条待结算单；没有就下单选一单进来
SETTLE_ID=$(get "/api/admin/settlements?page=1&size=20" "$AT" | "$PY" -c "
import sys,json
d=json.load(sys.stdin)['data']
print(next((s['id'] for s in d['list'] if s['status']==0), ''))")

if [ -z "$SETTLE_ID" ]; then
  echo "  .. 没有待结算单，先造一单"
  O=$(post /api/orders "$UT" '{"shopId":1,"addressId":1,"items":[{"productId":2,"qty":1}]}' | jq_get "['data']['orderId']")
  post /api/pay/prepay "$UT" "{\"orderId\":$O}" >/dev/null
  post /api/pay/mock-pay "$UT" "{\"orderId\":$O}" >/dev/null
  post "/api/merchant/orders/$O/accept" "$MT" '{}' >/dev/null
  post "/api/merchant/orders/$O/ready" "$MT" '{}' >/dev/null
  post "/api/rider/orders/$O/grab" "$RT" '{}' >/dev/null
  post "/api/rider/orders/$O/pickup" "$RT" '{"photo":"https://e.com/p.jpg"}' >/dev/null
  post "/api/rider/orders/$O/deliver" "$RT" '{"photo":"https://e.com/d.jpg"}' >/dev/null
  SETTLE_ID=$(get "/api/admin/settlements?page=1&size=20" "$AT" | "$PY" -c "
import sys,json
d=json.load(sys.stdin)['data']
print(next((s['id'] for s in d['list'] if s['status']==0), ''))")
fi

if [ -z "$SETTLE_ID" ]; then
  echo "  .. 跳过：没能造出待结算单"
else
  SHOP_INCOME=$(get "/api/admin/settlements?page=1&size=20" "$AT" | "$PY" -c "
import sys,json
d=json.load(sys.stdin)['data']
s=next(x for x in d['list'] if x['id']==$SETTLE_ID)
print(s['shopIncome'])")
  BEFORE=$(get /api/merchant/wallet "$MT" | jq_get "['data']['balance']")
  post "/api/admin/settlements/$SETTLE_ID/settle" "$AT" '{}' | "$PY" -c "import sys,json;d=json.load(sys.stdin);print('  结算:',d['code'],d['msg'])"
  AFTER=$(get /api/merchant/wallet "$MT" | jq_get "['data']['balance']")
  eq "$AFTER" "$((BEFORE+SHOP_INCOME))" "结算后商家余额增加 $SHOP_INCOME"
  # 幂等
  AGAIN=$(post "/api/admin/settlements/$SETTLE_ID/settle" "$AT" '{}' | jq_get "['code']")
  ne "$AGAIN" "0" "重复结算被拒"
fi

# ---------------------------------------------------------------
step "3. 智能派单"
put /api/admin/configs "$AT" '{"key":"delivery.dispatch_enabled","value":"true"}' >/dev/null
put /api/admin/configs "$AT" '{"key":"delivery.dispatch_peak_windows","value":"00:00-23:59"}' >/dev/null
O=$(post /api/orders "$UT" '{"shopId":1,"addressId":1,"items":[{"productId":2,"qty":1}]}' | jq_get "['data']['orderId']")
post /api/pay/prepay "$UT" "{\"orderId\":$O}" >/dev/null
post /api/pay/mock-pay "$UT" "{\"orderId\":$O}" >/dev/null
post "/api/merchant/orders/$O/accept" "$MT" '{}' >/dev/null
post "/api/merchant/orders/$O/ready" "$MT" '{}' >/dev/null
CNT=$(get /api/rider/dispatched "$RT" | "$PY" -c "import sys,json;print(len(json.load(sys.stdin)['data']))")
if [ "$CNT" -gt 0 ]; then
  ok "出餐后自动派单（$CNT 条待确认）"
  ACC=$(post "/api/rider/dispatched/$O/accept" "$RT" '{}' | jq_get "['code']")
  eq "$ACC" "0" "骑手确认接单"
  post "/api/rider/orders/$O/pickup" "$RT" '{"photo":"https://e.com/p.jpg"}' >/dev/null
  post "/api/rider/orders/$O/deliver" "$RT" '{"photo":"https://e.com/d.jpg"}' >/dev/null
  ST=$(get "/api/orders/$O" "$UT" | jq_get "['data']['status']")
  eq "$ST" "50" "派单订单完成"
else
  bad "出餐后没有派单（dispatch 可能未生效）"
fi
put /api/admin/configs "$AT" '{"key":"delivery.dispatch_peak_windows","value":"11:00-13:00,17:30-19:00"}' >/dev/null
echo "  .. 已恢复派单窗口配置"

# ---------------------------------------------------------------
step "4. 提现"
BAL=$(get /api/merchant/wallet "$MT" | jq_get "['data']['balance']")
MINW=$(get /api/merchant/wallet "$MT" | jq_get "['data']['minWithdraw']")
echo "  商家余额 $BAL 分，门槛 $MINW 分"

LOW=$(post /api/merchant/withdrawals "$MT" "{\"amount\":$((MINW-1))}" | jq_get "['code']")
ne "$LOW" "0" "低于门槛被拒"

OVER=$(post /api/merchant/withdrawals "$MT" "{\"amount\":$((BAL+10000))}" | jq_get "['code']")
ne "$OVER" "0" "超额申请被拒"

if [ "$BAL" -ge "$MINW" ]; then
  FROZEN_BEFORE=$(get /api/merchant/wallet "$MT" | jq_get "['data']['frozen']")
  WID=$(post /api/merchant/withdrawals "$MT" "{\"amount\":$MINW}" | jq_get "['data']")
  if [ -n "$WID" ] && [ "$WID" != "None" ]; then
    ok "提现申请成功 #$WID"
    NEWBAL=$(get /api/merchant/wallet "$MT" | jq_get "['data']['balance']")
    eq "$NEWBAL" "$((BAL-MINW))" "申请后余额扣减"
    NEWFROZEN=$(get /api/merchant/wallet "$MT" | jq_get "['data']['frozen']")
    eq "$NEWFROZEN" "$((FROZEN_BEFORE+MINW))" "申请后冻结增加"
    AUD=$(post "/api/admin/withdrawals/$WID/audit" "$AT" '{"pass":true}' | jq_get "['code']")
    eq "$AUD" "0" "后台审核打款"
    F2=$(get /api/merchant/wallet "$MT" | jq_get "['data']['frozen']")
    eq "$F2" "$FROZEN_BEFORE" "打款后冻结归零"
  else
    bad "提现申请失败"
  fi
else
  echo "  .. 跳过申请（余额 $BAL < 门槛 $MINW）"
fi

# ---------------------------------------------------------------
printf '\n\033[1;32m专项测试结果：通过 %d，失败 %d\033[0m\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] && exit 0 || exit 1
