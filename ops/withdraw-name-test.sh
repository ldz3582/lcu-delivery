#!/usr/bin/env bash
# 专项验证：后台提现列表里「骑手姓名」能否正确显示
# 背景：MerchantFinanceService.adminWithdrawals 的 SQL 用了
#       "u.nickname AS rider_name"，而骑手昵称实际在 user 表——需确认关联正确。
set -uo pipefail
BASE="${BASE:-http://127.0.0.1:8082}"
PY="${PY:-python3}"
ADMIN_PASSWORD="${ADMIN_PASSWORD:-Admin@123456}"

code_of() { "$PY" -c "import sys,json
try: print(json.load(sys.stdin).get('code'))
except Exception: print('PARSE_ERR')"; }
post() { curl -s -X POST "$BASE$1" -H 'Content-Type: application/json' ${2:+-H "Authorization: Bearer $2"} -d "${3:-{\}}"; }
get()  { curl -s "$BASE$1" ${2:+-H "Authorization: Bearer $2"}; }
tok()  { "$PY" -c "import sys,json;print((json.load(sys.stdin).get('data') or {}).get('token',''))"; }

AT=$(post /api/admin/login "" "{\"username\":\"admin\",\"password\":\"$ADMIN_PASSWORD\"}" | tok)
RT=$(post /api/auth/mock-login "" '{"openid":"mock_rider","role":"RIDER"}' | tok)
MT=$(post /api/auth/mock-login "" '{"openid":"mock_merchant","role":"MERCHANT"}' | tok)

echo "▶ 1. 给骑手和商家钱包补足余额（造提现前提）"
# 通过管理端无接口改余额，这里直接依赖已有结算；若无余额则用结算产生的
RBAL=$(get /api/rider/wallet "$RT" | "$PY" -c "import sys,json;print(json.load(sys.stdin)['data']['balance'])")
MBAL=$(get /api/merchant/wallet "$MT" | "$PY" -c "import sys,json;print(json.load(sys.stdin)['data']['balance'])")
echo "  骑手余额=$RBAL  商家余额=$MBAL"

echo
echo "▶ 2. 骑手提现（余额>=1000 才可申请）"
if [ "$RBAL" -ge 1000 ]; then
  RWID=$(post /api/rider/withdrawals "$RT" '{"amount":1000}' | "$PY" -c "import sys,json;print(json.load(sys.stdin).get('data',''))")
  echo "  骑手提现单 #$RWID"
else
  echo "  跳过：骑手余额不足 ($RBAL<1000)"
  RWID=""
fi

echo
echo "▶ 3. 商提现（对照）"
if [ "$MBAL" -ge 1000 ]; then
  MWID=$(post /api/merchant/withdrawals "$MT" '{"amount":1000}' | "$PY" -c "import sys,json;print(json.load(sys.stdin).get('data',''))")
  echo "  商家提现单 #$MWID"
else
  MWID=""
fi

echo
echo "▶ 4. 后台提现列表 —— 重点检查姓名列"
get '/api/admin/withdrawals?page=1&size=20' "$AT" | "$PY" -c '
import sys, json
d = json.load(sys.stdin)
if d.get("code") != 0:
    print("  接口失败:", d)
    raise SystemExit
rows = d["data"]["list"] if isinstance(d["data"], dict) else d["data"]
print("  共", len(rows), "条")
bad = 0
for r in rows:
    ot = r.get("ownerType")
    who = r.get("shopName") or r.get("riderName") or ""
    label = {2: "商家", 3: "骑手"}.get(ot, f"type{ot}")
    if not who:
        bad += 1
        print(f"  ✗ #{r.get(\"id\")} {label} owner={r.get(\"ownerId\")} 金额={r.get(\"amount\")} -> 姓名为空!")
    else:
        print(f"  ✓ #{r.get(\"id\")} {label} {who} 金额={r.get(\"amount\")} 状态={r.get(\"status\")}")
print()
print("  姓名为空的记录数:", bad)
'
