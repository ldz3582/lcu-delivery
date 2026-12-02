#!/usr/bin/env bash
# 复现并验证：店铺券领取后，重新进店应显示「已领取」
set -uo pipefail
BASE="${BASE:-http://127.0.0.1:8082}"
PY="${PY:-python3}"
RID="${RID:-$(date +%H%M%S)}"

post() { curl -s -X POST "$BASE$1" -H 'Content-Type: application/json' ${2:+-H "Authorization: Bearer $2"} -d "${3:-{\}}"; }
get()  { curl -s "$BASE$1" ${2:+-H "Authorization: Bearer $2"}; }

TOK=$(post /api/auth/mock-login "" "{\"openid\":\"couponfix-$RID\",\"role\":\"USER\"}" | "$PY" -c "
import sys,json;print((json.load(sys.stdin).get('data') or {}).get('token',''))")
echo "测试用户: couponfix-$RID"

# 1) 进店，看本店券
S1=$(get /api/shops/1 "$TOK")
CID=$(echo "$S1" | "$PY" -c "
import sys,json
d=json.load(sys.stdin)['data']
cs=[c for c in (d.get('coupons') or []) if not c.get('claimed')]
print(cs[0]['id'] if cs else '')")
if [ -z "$CID" ]; then echo "没有可领的券，退出"; exit 1; fi
BEFORE=$(echo "$S1" | "$PY" -c "
import sys,json
d=json.load(sys.stdin)['data']
c=[x for x in (d.get('coupons') or []) if x['id']==$CID][0]
print('claimed' if c.get('claimed') else 'unclaimed')")
echo "1) 进店：券 $CID 状态 = $BEFORE"

# 2) 领取
R=$(post "/api/coupons/$CID/claim" "$TOK" '{}')
CODE=$(echo "$R" | "$PY" -c "import sys,json;print(json.load(sys.stdin).get('code'))")
echo "2) 领取结果 code=$CODE"

# 3) 退出店铺（模拟），重新进店
echo "3) 重新进入店铺（重新请求详情）..."
AFTER=$(get /api/shops/1 "$TOK" | "$PY" -c "
import sys,json
d=json.load(sys.stdin)['data']
c=[x for x in (d.get('coupons') or []) if x['id']==$CID]
print('claimed' if (c and c[0].get('claimed')) else 'unclaimed')")
echo "   券 $CID 状态 = $AFTER"

# 4) 未登录访问（应能看，但 claimed 都是 false）
ANON=$(get /api/shops/1 "" | "$PY" -c "
import sys,json
d=json.load(sys.stdin).get('data') or {}
cs=d.get('coupons') or []
print(f'{len(cs)} 张券, claimed=true 的有 ' + str(sum(1 for c in cs if c.get('claimed'))))")
echo "4) 未登录访问店铺: $ANON"

# 5) 领券中心 available 不应再出现这张券
AVAIL=$(get '/api/coupons/available?shopId=1' "$TOK" | "$PY" -c "
import sys,json
d=json.load(sys.stdin).get('data') or []
print('仍在可领列表' if any(c['id']==$CID for c in d) else '已从可领列表移除')")
echo "5) 领券中心：$AVAIL"

echo
FAIL=0
[ "$AFTER" = "claimed" ] || { echo "✗ 重新进店仍显示可领取（BUG 未修复）"; FAIL=1; }
[ "$AVAIL" = "已从可领列表移除" ] || { echo "✗ 领券中心仍可重复领取"; FAIL=1; }
echo "$ANON" | grep -q 'claimed=true 的有 0' || { echo "✗ 未登录访问异常"; FAIL=1; }
[ "$FAIL" = "0" ] && echo "✓ 全部通过：领取后重新进店显示已领取，领券中心也已移除"
exit $FAIL
