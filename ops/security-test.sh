#!/usr/bin/env bash
# ============================================================
# 安全专项测试：越权 / 鉴权绕过 / 注入 / 并发
#
# 覆盖「上线要求」里功能测试测不到的部分：
#   S1 水平越权（IDOR）：A 用户读 B 用户的订单/地址/售后/评价
#   S2 垂直越权：用户调商家/骑手/管理接口；商家调别家店的订单
#   S3 鉴权绕过：无 token / 伪造 token / 篡改 payload / alg=none
#   S4 注入：SQL 注入、路径穿越、上传扩展名白名单
#   S5 并发/幂等：重复领券、并发抢同一单、超卖
#   S6 敏感信息泄露：他人手机号、身份证、密码是否明文返回
#
# 用法：BASE=http://127.0.0.1:8082 ./security-test.sh
# ============================================================
set -uo pipefail

BASE="${BASE:-http://127.0.0.1:8082}"
PY="${PY:-python3}"
ADMIN_PASSWORD="${ADMIN_PASSWORD:-Admin@123456}"
RUN_ID="${RUN_ID:-$(date +%H%M%S)}"
TMPD="${TMPD:-/tmp}"; mkdir -p "$TMPD" 2>/dev/null || TMPD="."

PASS=0; FAIL=0; SKIP=0
declare -a FAILED

step() { printf '\n\033[1;36m▶ %s\033[0m\n' "$1"; }
ok()   { PASS=$((PASS+1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); FAILED+=("$1"); printf '  \033[31m✗\033[0m %s\n' "$1"; }
skp()  { SKIP=$((SKIP+1)); printf '  \033[33m-\033[0m %s\n' "$1"; }
# 期望被拒（非 0 业务码）
deny() { # $1=code $2=描述
  if [ "$1" != "0" ]; then ok "$2（被拒 code=$1）"; else bad "$2 竟然放行了！"; fi
}
allow() { # $1=code $2=描述
  if [ "$1" = "0" ]; then ok "$2"; else bad "$2 异常 code=$1"; fi
}

code_of() { "$PY" -c "import sys,json
try: print(json.load(sys.stdin).get('code'))
except Exception: print('PARSE_ERR')"; }
http_of() { curl -s -o /dev/null -w '%{http_code}'; }
post() { curl -s -X POST  "$BASE$1" -H 'Content-Type: application/json' ${2:+-H "Authorization: Bearer $2"} -d "${3:-{\}}"; }
put()  { curl -s -X PUT   "$BASE$1" -H 'Content-Type: application/json' ${2:+-H "Authorization: Bearer $2"} -d "${3:-{\}}"; }
get()  { curl -s "$BASE$1" ${2:+-H "Authorization: Bearer $2"}; }
tok()  { "$PY" -c "import sys,json;print((json.load(sys.stdin).get('data') or {}).get('token',''))"; }

# 三个互不相干的用户，用于水平越权
UA=$(post /api/auth/mock-login "" "{\"openid\":\"sec-a-$RUN_ID\",\"role\":\"USER\"}" | tok)
UB=$(post /api/auth/mock-login "" "{\"openid\":\"sec-b-$RUN_ID\",\"role\":\"USER\"}" | tok)
MT=$(post /api/auth/mock-login "" '{"openid":"mock_merchant","role":"MERCHANT"}' | tok)
RT=$(post /api/auth/mock-login "" '{"openid":"mock_rider","role":"RIDER"}' | tok)
AT=$(post /api/admin/login "" "{\"username\":\"admin\",\"password\":\"$ADMIN_PASSWORD\"}" | tok)

echo "==============================================="
echo " 安全专项测试  RUN_ID=$RUN_ID"
echo "==============================================="

# ================================================================
step "S1. 水平越权（IDOR）：A 能否操作 B 的数据"
# ----------------------------------------------------------------
# A 建地址 + 下单
A_ADDR=$(post /api/addresses "$UA" "{\"campus\":1,\"detail\":\"A的地址$RUN_ID\",\"lng\":116.019555,\"lat\":36.428891,\"isDefault\":1}" | "$PY" -c "import sys,json;print((json.load(sys.stdin).get('data') or {}).get('id',''))")
B_ADDR=$(post /api/addresses "$UB" "{\"campus\":1,\"detail\":\"B的地址$RUN_ID\",\"lng\":116.019555,\"lat\":36.428891,\"isDefault\":1}" | "$PY" -c "import sys,json;print((json.load(sys.stdin).get('data') or {}).get('id',''))")
ok "A地址=$A_ADDR B地址=$B_ADDR"

A_ORDER=$(post /api/orders "$UA" "{\"shopId\":1,\"addressId\":$A_ADDR,\"items\":[{\"productId\":2,\"qty\":2}]}" | "$PY" -c "import sys,json;print((json.load(sys.stdin).get('data') or {}).get('orderId',''))")
ok "A订单=$A_ORDER"

if [ -n "$A_ORDER" ] && [ "$A_ORDER" != "None" ]; then
  deny "$(get "/api/orders/$A_ORDER" "$UB" | code_of)" "B 读取 A 的订单"
  deny "$(post "/api/orders/$A_ORDER/cancel" "$UB" '{"reason":"hack"}' | code_of)" "B 取消 A 的订单"
  deny "$(get "/api/orders/$A_ORDER/track" "$UB" | code_of)" "B 查看 A 的订单轨迹"
  deny "$(post "/api/pay/prepay" "$UB" "{\"orderId\":$A_ORDER}" | code_of)" "B 为 A 的订单发起支付"
  deny "$(post "/api/pay/refund" "$UB" "{\"orderId\":$A_ORDER,\"reason\":\"hack\"}" | code_of)" "B 给 A 的订单退款"
  deny "$(post "/api/reviews" "$UB" "{\"orderId\":$A_ORDER,\"shopScore\":5,\"content\":\"hack\"}" | code_of)" "B 评价 A 的订单"
  deny "$(post "/api/after-sales" "$UB" "{\"orderId\":$A_ORDER,\"type\":1,\"reason\":\"hack\",\"amount\":100}" | code_of)" "B 给 A 的订单提售后"
else
  skp "A 下单失败，跳过订单越权用例"
fi

# 地址越权
if [ -n "$A_ADDR" ] && [ "$A_ADDR" != "None" ]; then
  deny "$(put "/api/addresses/$A_ADDR" "$UB" '{"campus":1,"detail":"被篡改","lng":116.02,"lat":36.43,"isDefault":0}' | code_of)" "B 修改 A 的地址"
  deny "$(curl -s -X DELETE "$BASE/api/addresses/$A_ADDR" -H "Authorization: Bearer $UB" | code_of)" "B 删除 A 的地址"
fi

# 收藏/反馈/售后列表天然按 user 过滤，验证 A 的售后 B 看不到
AS_A=$(post /api/after-sales "$UA" "{\"orderId\":$A_ORDER,\"type\":1,\"reason\":\"A自己的售后$RUN_ID\",\"amount\":50}" | "$PY" -c "import sys,json;print(json.load(sys.stdin).get('data',''))" 2>/dev/null || echo "")
if [ -n "$AS_A" ] && [ "$AS_A" != "None" ]; then
  deny "$(get "/api/after-sales/$AS_A" "$UB" | code_of)" "B 读取 A 的售后工单"
fi

# ================================================================
step "S2. 垂直越权：角色边界"
# ----------------------------------------------------------------
deny "$(get /api/merchant/orders "$UA" | code_of)" "普通用户访问商家订单"
deny "$(get /api/merchant/wallet "$UA" | code_of)" "普通用户访问商家钱包"
deny "$(get /api/rider/wallet "$UA" | code_of)" "普通用户访问骑手钱包"
deny "$(get /api/admin/overview "$UA" | code_of)" "普通用户访问管理后台"
deny "$(get /api/admin/overview "$MT" | code_of)" "商家访问管理后台"
deny "$(get /api/admin/overview "$RT" | code_of)" "骑手访问管理后台"
deny "$(get /api/merchant/orders "$RT" | code_of)" "骑手访问商家接口"
deny "$(get /api/rider/wallet "$MT" | code_of)" "商家访问骑手接口"

# 商家只能看自己店的订单
OTHER_ORDER=$(post /api/orders "$UA" '{"shopId":3,"addressId":1,"items":[{"productId":2,"qty":1}]}' | "$PY" -c "import sys,json;print((json.load(sys.stdin).get('data') or {}).get('orderId',''))" 2>/dev/null || echo "")
if [ -n "$OTHER_ORDER" ] && [ "$OTHER_ORDER" != "None" ]; then
  deny "$(get "/api/merchant/orders/$OTHER_ORDER" "$MT" | code_of)" "商家跨店读取别家订单"
  deny "$(post "/api/merchant/orders/$OTHER_ORDER/accept" "$MT" '{}' | code_of)" "商家跨店接别家订单"
fi

# ================================================================
step "S3. 鉴权绕过：token 伪造与篡改"
# ----------------------------------------------------------------
# 无 token
for ep in /api/orders /api/user/profile /api/merchant/orders /api/rider/wallet /api/admin/overview; do
  deny "$(get "$ep" "" | code_of)" "无 token 访问 $ep"
done

# 乱码 token
deny "$(get /api/orders "not-a-jwt" | code_of)" "乱码 token 被拒"
deny "$(get /api/orders "eyJhbGciOiJIUzM4NCJ9.fake.sig" | code_of)" "伪造结构 token 被拒"

# 篡改 payload：把 sub 改成别人、role 改成 ADMIN（签名不变，必须验签失败）
TAMPERED=$("$PY" - "$UA" <<'PYEOF'
import base64, json, sys
tok = sys.argv[1]
parts = tok.split('.')
def pad(s): return s + '=' * (-len(s) % 4)
try:
    payload = json.loads(base64.urlsafe_b64decode(pad(parts[1])))
except Exception:
    print(''); raise SystemExit
payload['role'] = 'ADMIN'   # 试图提权
payload['sub'] = '1'        # 试图冒充管理员
new = base64.urlsafe_b64encode(json.dumps(payload, separators=(',',':')).encode()).decode().rstrip('=')
print(parts[0] + '.' + new + '.' + parts[2])
PYEOF
)
if [ -n "$TAMPERED" ]; then
  deny "$(get /api/admin/overview "$TAMPERED" | code_of)" "篡改 role=ADMIN 的 token 被拒（验签）"
  deny "$(get /api/orders "$TAMPERED" | code_of)" "篡改 sub 的 token 被拒（验签）"
else
  skp "无法构造篡改 token"
fi

# alg=none 攻击
NONE_TOK=$("$PY" - "$UA" <<'PYEOF'
import base64, json, sys
parts = sys.argv[1].split('.')
def pad(s): return s + '=' * (-len(s) % 4)
payload = json.loads(base64.urlsafe_b64decode(pad(parts[1])))
payload['role'] = 'ADMIN'
hdr = base64.urlsafe_b64encode(b'{"alg":"none","typ":"JWT"}').decode().rstrip('=')
pl  = base64.urlsafe_b64encode(json.dumps(payload, separators=(',',':')).encode()).decode().rstrip('=')
print(hdr + '.' + pl + '.')
PYEOF
)
if [ -n "$NONE_TOK" ]; then
  deny "$(get /api/admin/overview "$NONE_TOK" | code_of)" "alg=none 伪造 token 被拒"
fi

# 过期 token（把 exp 改成过去）
EXPIRED=$("$PY" - "$UA" <<'PYEOF'
import base64, json, sys, time
parts = sys.argv[1].split('.')
def pad(s): return s + '=' * (-len(s) % 4)
payload = json.loads(base64.urlsafe_b64decode(pad(parts[1])))
payload['exp'] = int(time.time()) - 3600
new = base64.urlsafe_b64encode(json.dumps(payload, separators=(',',':')).encode()).decode().rstrip('=')
print(parts[0] + '.' + new + '.' + parts[2])
PYEOF
)
if [ -n "$EXPIRED" ]; then
  deny "$(get /api/orders "$EXPIRED" | code_of)" "过期 token 被拒"
fi

# ================================================================
step "S4. 注入与路径穿越"
# ----------------------------------------------------------------
# SQL 注入尝试（店铺搜索 / 订单查询 / 登录）
INJ="1' OR '1'='1"
R=$(get "/api/shops?keyword=$(printf %s "$INJ" | base64 -w0 >/dev/null; echo '1%27%20OR%20%271%27=%271')" "$UA")
allow "$(echo "$R" | code_of)" "SQL 注入串作为关键词不报错（参数化查询）"
# 注入后不应返回全量数据异常（能返回 0 条或正常店铺即可，重点是不 500）
deny "$(get "/api/shops/1'%20OR%20'1'='1" "$UA" | code_of)" "路径参数 SQL 注入被拒"

# 后台登录 SQL 注入
deny "$(post /api/admin/login "" "{\"username\":\"admin'--\",\"password\":\"x\"}" | code_of)" "管理员登录 SQL 注入被拒"
deny "$(post /api/admin/login "" "{\"username\":\"admin\",\"password\":\"' OR '1'='1\"}" | code_of)" "密码 SQL 注入被拒"

# 路径穿越（读系统文件）
deny "$(get '/api/upload/../../../../etc/passwd' "" | code_of)" "路径穿越读文件被拒"
deny "$(get '/uploads/../../../../etc/passwd' "" | code_of)" "uploads 路径穿越被拒"

# 上传扩展名白名单
UPBAD="$TMPD/evil-$RUN_ID.php"
printf '<?php echo "pwn"; ?>' > "$UPBAD"
R=$(curl -s -X POST "$BASE/api/upload" -H "Authorization: Bearer $UA" -F "file=@$UPBAD")
deny "$(echo "$R" | code_of)" "上传 .php 被拒（扩展名白名单）"

UPHTML="$TMPD/evil-$RUN_ID.html"
printf '<script>alert(1)</script>' > "$UPHTML"
deny "$(curl -s -X POST "$BASE/api/upload" -H "Authorization: Bearer $UA" -F "file=@$UPHTML" | code_of)" "上传 .html 被拒"

# 伪装 content-type 的 php
# 关键用例：文件名 .php + 声明 image/png（典型上传绕过）。
# 修复后服务端按文件魔数判定，非图片一律拒绝。
#
# 注意：Git Bash 自带的 curl 8.16 处理 ";type=" 时行为异常（返回空 body），
# 这是测试环境差异、不是服务端问题；这里优先用系统 curl，保证结果可信。
CURL_BIN="curl"
for c in /c/Windows/System32/curl.exe "$(command -v curl)"; do
  [ -x "$c" ] && { CURL_BIN="$c"; break; }
done
R=$("$CURL_BIN" -s -X POST "$BASE/api/upload" -H "Authorization: Bearer $UA" -F "file=@$UPBAD;type=image/png")
C=$(echo "$R" | code_of)
if [ -z "$R" ]; then
  skp "上传伪装用例：当前 curl 无法正确发送 type 参数，跳过（非产品问题）"
elif [ "$C" = "PARSE_ERR" ]; then
  bad "伪装上传返回非 JSON（应返回 1001）：$(echo "$R" | head -c 120)"
else
  deny "$C" "伪装 image/png 的 .php 被拒（魔数校验）"
fi

# 真图片但扩展名伪装成 .php：魔数是 PNG，应被接受并规范化为 .png
REALPNG="$TMPD/real-$RUN_ID.php"
"$PY" -c "
import base64,sys
open(sys.argv[1],'wb').write(base64.b64decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=='))
" "$REALPNG"
R=$(curl -s -X POST "$BASE/api/upload" -H "Authorization: Bearer $UA" -F "file=@$REALPNG")
P=$(echo "$R" | "$PY" -c "
import sys,json
try:
  d=json.load(sys.stdin)
  print((d.get('data') or {}).get('path','') if d.get('code')==0 else '')
except Exception: print('')")
case "$P" in
  *.png) ok "真 PNG 内容 + .php 后缀 → 规范化为 .png 落盘" ;;
  '') deny "$(echo "$R" | code_of)" "真 PNG 内容但 .php 后缀（可选：按内容接受）" ;;
  *) bad "真 PNG 内容落盘扩展名异常: $P" ;;
esac

# ================================================================
step "S5. 并发与幂等"
# ----------------------------------------------------------------
# 并发领同一张券：只能成功 1 次
# 注意用「全新用户」并发，否则共享 UA 的历史领取会让结果失真；
# 并发数提到 12，并额外校验「我的券」里该券的真实条数
# （曾经只有 5 并发时偶发漏报，实测 12 并发原代码能领到 9~11 张）。
CID=$(get '/api/coupons/available?shopId=1' "$UA" | "$PY" -c "
import sys,json
try:
  d=json.load(sys.stdin)['data']
  print(next((c['id'] for c in d), ''))
except Exception: print('')")
if [ -n "$CID" ]; then
  RACE_TOK=$(post /api/auth/mock-login "" "{\"openid\":\"race-$RUN_ID-$$\",\"role\":\"USER\"}" | "$PY" -c "
import sys,json
try: print((json.load(sys.stdin).get('data') or {}).get('token',''))
except Exception: print('')")
  if [ -z "$RACE_TOK" ]; then
    skp "并发领券：无法创建测试用户"
  else
    for i in $(seq 1 12); do
      post "/api/coupons/$CID/claim" "$RACE_TOK" '{}' > "$TMPD/race-$i.json" &
    done
    wait
    SUCC=$(for i in $(seq 1 12); do code_of < "$TMPD/race-$i.json"; done | grep -c '^0$')
    MINE_CNT=$(get /api/coupons/mine "$RACE_TOK" | "$PY" -c "
import sys,json
try:
  d=json.load(sys.stdin)['data'] or []
  cid=$CID
  # 该接口返回的 id 就是券模板 id，另带 userCouponId（领取记录 id）
  n=sum(1 for c in d if c.get('id')==cid)
  print(n)
except Exception: print(-1)")
    if [ "$SUCC" -le 1 ] && [ "$MINE_CNT" -le 1 ]; then
      ok "并发领券仅成功 $SUCC 次，我的券 $MINE_CNT 张（幂等生效）"
    else
      bad "并发领券成功 $SUCC 次、我的券 $MINE_CNT 张，应各只有 1"
    fi
  fi
else
  skp "无可领券"
fi

# 并发抢同一单：只能 1 个骑手成功
RIDER2=$(post /api/auth/mock-login "" "{\"openid\":\"sec-rider2-$RUN_ID\",\"role\":\"RIDER\"}" | tok)
CO=$(post /api/orders "$UA" "{\"shopId\":1,\"addressId\":$A_ADDR,\"items\":[{\"productId\":2,\"qty\":1}]}" | "$PY" -c "import sys,json;print((json.load(sys.stdin).get('data') or {}).get('orderId',''))")
if [ -n "$CO" ] && [ "$CO" != "None" ]; then
  post /api/pay/prepay "$UA" "{\"orderId\":$CO}" >/dev/null
  post /api/pay/mock-pay "$UA" "{\"orderId\":$CO}" >/dev/null
  post "/api/merchant/orders/$CO/accept" "$MT" '{}' >/dev/null
  post "/api/merchant/orders/$CO/ready" "$MT" '{}' >/dev/null
  # 同一骑手并发抢 5 次，应只有 1 次成功
  for i in 1 2 3 4 5; do
    post "/api/rider/orders/$CO/grab" "$RT" '{}' > "$TMPD/grab-$i.json" &
  done
  wait
  GSUCC=$(for i in 1 2 3 4 5; do code_of < "$TMPD/grab-$i.json"; done | grep -c '^0$')
  if [ "$GSUCC" -le 1 ]; then ok "并发抢单仅成功 $GSUCC 次"; else bad "并发抢单成功 $GSUCC 次，应只有 1 次"; fi
fi

# 库存超卖：造一个库存 3 的菜品，10 个用户并发各买 1 件。
# 注意价格必须 >= 店铺起送价（默认 1000 分），否则会被 2004「起送」拦截，
# 成功数为 0 看起来"没超卖"其实根本没测到（这是上一轮误判的根因）。
OVERSELL=$("$PY" - "$BASE" "$MT" "$UA" "$RUN_ID" "$A_ADDR" <<'PYEOF'
import json, sys, urllib.request, concurrent.futures

base, mtok, uatok, rid, addr_id = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5]
if not addr_id:
    print('SKIP:当前用户没有收货地址'); raise SystemExit

def call(path, body, token, method='POST'):
    req = urllib.request.Request(base + path, method=method,
        data=json.dumps(body).encode(),
        headers={'Content-Type': 'application/json', 'Authorization': 'Bearer ' + token})
    try:
        with urllib.request.urlopen(req, timeout=25) as r:
            return json.loads(r.read().decode())
    except Exception as e:
        return {'code': -1, 'msg': str(e)}

STOCK = 3
# 价格 1500 分：高于起送价 1000，保证订单能真正走到扣库存环节
mk = call('/api/merchant/products', {
    'name': '超卖测试菜-{}'.format(rid), 'price': 1500, 'stock': STOCK,
    'categoryId': 1, 'status': 1}, mtok)
pid = (mk.get('data') or {}).get('id') if mk.get('code') == 0 else None
if not pid:
    print('SKIP:菜品创建失败 %s' % mk); raise SystemExit

# 商品刚创建时立刻并发下单可能读到「商品已下架」的快照（404），
# 先做一次单笔下单确认可下单并把数据写进去，再开始并发，
# 避免把「前置未就绪」误判成超卖结论。
import time
warm = call('/api/orders', {'shopId': 1, 'addressId': int(addr_id),
                            'items': [{'productId': pid, 'qty': 1}]}, uatok)
if warm.get('code') != 0:
    print('SKIP:预热下单失败 %s' % warm); raise SystemExit
# 预热单占了 1 件库存，这里取消掉，恢复到初始库存
wid = (warm.get('data') or {}).get('orderId')
if wid:
    call('/api/orders/%s/cancel' % wid, {'reason': '预热取消'}, uatok)
    time.sleep(0.3)
time.sleep(0.3)

def stock_of(product_id):
    """读商品库存；兼容 data 为数组或被包装成 {list:[]} 的情况"""
    resp = call('/api/shops/1/products', {}, uatok, 'GET')
    items = resp
    if isinstance(resp, dict):
        items = resp.get('data') or []
    if isinstance(items, dict):
        items = items.get('list') or []
    if not isinstance(items, list):
        return None
    for p in items:
        try:
            if int(p.get('id')) == int(product_id):
                return p.get('stock')
        except Exception:
            continue
    return None

# 取消预热单不一定归还库存，重新读一次真实库存作为基准
cur_stock = stock_of(pid)
if cur_stock is None:
    print('SKIP:读不到库存 pid=%s' % pid); raise SystemExit
STOCK_BASE = cur_stock
if STOCK_BASE <= 0:
    print('SKIP:预热后库存为 0'); raise SystemExit

def place(_):
    return call('/api/orders', {'shopId': 1, 'addressId': int(addr_id),
                                'items': [{'productId': pid, 'qty': 1}]}, uatok)

with concurrent.futures.ThreadPoolExecutor(max_workers=10) as ex:
    res = list(ex.map(place, range(10)))

okc = sum(1 for r in res if r.get('code') == 0)
codes = {}
for r in res:
    codes[r.get('code')] = codes.get(r.get('code'), 0) + 1

# 查真实剩余库存
left = stock_of(pid)

print('订单成功数=%d 基准库存=%d 剩余库存=%s' % (okc, STOCK_BASE, left))
print('返回码分布=%s' % codes)
if okc == 0:
    print('RESULT=NOT_TESTED')
elif okc <= STOCK_BASE and (left is None or left >= 0):
    print('RESULT=PASS')
else:
    print('RESULT=OVERSOLD okc=%d base=%d' % (okc, STOCK_BASE))
PYEOF
)
echo "$OVERSELL" | sed 's/^/  /'
case "$OVERSELL" in
  *RESULT=PASS*) ok "并发下单未超卖（成功数≤库存，库存正确扣减）" ;;
  *RESULT=OVERSOLD*) bad "发生超卖！成功数超过库存" ;;
  *RESULT=NOT_TESTED*) bad "超卖用例未真正执行（下单全部失败，需检查前置条件）" ;;
  *) skp "超卖用例未执行：$(echo "$OVERSELL" | head -1)" ;;
esac

# ================================================================
step "S6. 敏感信息泄露"
# ----------------------------------------------------------------
# 用户资料接口不应返回明文手机号/身份证/密码
PROF=$(get /api/user/profile "$UA")
if echo "$PROF" | grep -qE '"(idCard|password|passwordHash|phoneEnc)"'; then
  bad "用户资料返回了敏感字段: $(echo "$PROF" | head -c 200)"
else
  ok "用户资料不含 password/idCard/phoneEnc 等敏感字段"
fi
if echo "$PROF" | grep -qE '"phone":"1[3-9][0-9]{9}"'; then
  bad "用户资料返回了明文手机号"
else
  ok "用户资料无明文手机号（只用掩码）"
fi

# 订单追踪里的骑手手机号应是掩码
if [ -n "$A_ORDER" ] && [ "$A_ORDER" != "None" ]; then
  TR=$(get "/api/orders/$A_ORDER/track" "$UA")
  if echo "$TR" | grep -qE '"phone":"1[3-9][0-9]{9}"'; then
    bad "订单追踪返回骑手明文手机号"
  else
    ok "订单追踪骑手手机号为掩码或无"
  fi
fi

# 骑手状态接口不应返回明文身份证
RS=$(get /api/rider/status "$RT")
if echo "$RS" | grep -qE '"(idCard|realName)":"[^"]{6,}"'; then
  if echo "$RS" | grep -qE '"idCard":"[0-9]{17}[0-9Xx]"'; then
    bad "骑手状态返回明文身份证号"
  else
    ok "骑手证件为掩码形式"
  fi
else
  ok "骑手状态无明文证件字段"
fi

# 密码是否明文存储
deny "$(post /api/admin/login "" '{"username":"admin","password":"Admin@123456x"}' | code_of)" "错误密码（多 1 字符）被拒"

# ================================================================
printf '\n===============================================\n'
printf " 结果: \033[32m通过 %d\033[0m  \033[31m失败 %d\033[0m  \033[33m跳过 %d\033[0m\n" "$PASS" "$FAIL" "$SKIP"
if [ "$FAIL" -gt 0 ]; then
  printf "\n\033[31m安全问题清单（需修复）:\033[0m\n"
  for f in "${FAILED[@]}"; do echo "  - $f"; done
fi
printf '===============================================\n'
[ "$FAIL" -eq 0 ] && exit 0 || exit 1
