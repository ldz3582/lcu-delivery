#!/usr/bin/env bash
# ============================================================
# 全功能细致测试（Full sweep）
#
# 设计原则：
#  1) 覆盖所有业务模块，不遗漏：认证/用户/地址/围栏/店铺/商品/购物车/订单/
#     支付/优惠券/评价/售后/收藏/反馈/公告/Banner/上传/通知/身份核验/
#     商家（店铺/菜品/分类/规格/接单/券/资金/提现/评价/售后）/
#     骑手（入驻/抢单/派单/取送/异常/位置/资金/提现/设置/处罚）/管理后台（全模块）
#  2) 每个功能至少正反两向：正常成功 + 异常应拒
#  3) 断言"应该失败"的用例必须真的失败，避免误判
#
# 用法：
#   BASE=http://127.0.0.1:8082 ./full-sweep-test.sh
#   RUN_ID=xxx ./full-sweep-test.sh       # 多轮比对用
# ============================================================
set -uo pipefail

BASE="${BASE:-http://127.0.0.1:8082}"
PY="${PY:-python3}"
ADMIN_PASSWORD="${ADMIN_PASSWORD:-Admin@123456}"
RUN_ID="${RUN_ID:-$(date +%H%M%S)}"
OUT="${OUT:-./sweep-$RUN_ID.log}"
TMPD="${TMPD:-${TMPDIR:-/tmp}}"; mkdir -p "$TMPD" 2>/dev/null || TMPD="."

PASS=0; FAIL=0; SKIP=0
declare -a FAILED

step() { printf '\n\033[1;36m▶ %s\033[0m\n' "$1"; }
ok()   { PASS=$((PASS+1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); FAILED+=("$1"); printf '  \033[31m✗\033[0m %s\n' "$1"; }
skp()  { SKIP=$((SKIP+1)); printf '  \033[33m-\033[0m %s\n' "$1"; }

# 断言 HTTP 业务码
expect() { # $1=实际code $2=期望code $3=描述
  if [ "$1" = "$2" ]; then ok "$3"; else bad "$3 期望code=$2 实际=$1"; fi
}
expect_ne() { # 实测必须不等于
  if [ "$1" != "$2" ]; then ok "$3"; else bad "$3 期望≠$2 实际=$1"; fi
}
expect_in() { # $1=实际 $2=逗号分隔期望集合 $3=描述
  case ",$2," in *",$1,"*) ok "$3" ;; *) bad "$3 期望∈{$2} 实际=$1" ;; esac
}

jq_get() { "$PY" -c "import sys,json;d=json.load(sys.stdin);print(eval('d'+sys.argv[1]))" "$1"; }
post() { curl -s -X POST  "$BASE$1" -H 'Content-Type: application/json' ${2:+-H "Authorization: Bearer $2"} -d "${3:-{\}}"; }
put()  { curl -s -X PUT   "$BASE$1" -H 'Content-Type: application/json' ${2:+-H "Authorization: Bearer $2"} -d "${3:-{\}}"; }
del()  { curl -s -X DELETE "$BASE$1" -H 'Content-Type: application/json' ${2:+-H "Authorization: Bearer $2"} -d "${3:-{\}}"; }
get()  { curl -s "$BASE$1" ${2:+-H "Authorization: Bearer $2"}; }

# 新增类接口统一返回 {"id":N} 或标量；兼容两种
new_id() { "$PY" -c "
import sys,json
try:
    d=json.load(sys.stdin)
except Exception:
    print(''); raise SystemExit
if d.get('code')!=0: print(''); raise SystemExit
v=d.get('data')
print(v.get('id','') if isinstance(v,dict) else (v if v is not None else ''))"; }

# 安全下单：返回 orderId；失败时打印真实返回并返回空
place_order() { # $1=token $2=items-json $3=描述
  local resp oid
  resp=$(post /api/orders "$1" "{\"shopId\":1,\"addressId\":1,\"items\":$2}")
  oid=$(echo "$resp" | "$PY" -c "
import sys,json
try: print((json.load(sys.stdin).get('data') or {}).get('orderId',''))
except Exception: print('')")
  if [ -z "$oid" ] || [ "$oid" = "None" ]; then
    bad "$3 下单失败: $(echo "$resp" | head -c 100)"
    echo ""
  else
    echo "$oid"
  fi
}

code_of() { "$PY" -c "import sys,json
try: print(json.load(sys.stdin).get('code'))
except Exception: print('PARSE_ERR')"; }

echo "==============================================="
echo " 全功能测试  RUN_ID=$RUN_ID  BASE=$BASE"
echo "==============================================="

# ================================================================
step "A. 认证与账号"
# ----------------------------------------------------------------
R=$(post /api/auth/mock-login "" '{"openid":"mock_user","role":"USER"}')
UT=$(echo "$R" | "$PY" -c "import sys,json;d=json.load(sys.stdin);print(d['data']['token'] if d['code']==0 else '')")
expect "$(echo "$R" | code_of)" "0" "用户 mock 登录"

MT=$(post /api/auth/mock-login "" '{"openid":"mock_merchant","role":"MERCHANT"}' | jq_get "['data']['token']")
RT=$(post /api/auth/mock-login "" '{"openid":"mock_rider","role":"RIDER"}' | jq_get "['data']['token']")
AT=$(post /api/admin/login "" "{\"username\":\"admin\",\"password\":\"$ADMIN_PASSWORD\"}" | jq_get "['data']['token']")
[ -n "$MT" ] && ok "商家登录" || bad "商家登录失败"
[ -n "$RT" ] && ok "骑手登录" || bad "骑手登录失败"
[ -n "$AT" ] && ok "管理员登录" || bad "管理员登录失败"

expect "$(post /api/admin/login "" '{"username":"admin","password":"wrong"}' | code_of)" "401" "管理员错误密码被拒"
expect "$(post /api/auth/mock-login "" '{}' | code_of)" "1001" "mock 登录缺参数被拒"
expect "$(post /api/auth/stu-login "" '{"stuNo":"20211234567"}' | code_of)" "0" "学号登录"
expect_ne "$(post /api/auth/stu-login "" '{"stuNo":"12"}' | code_of)" "0" "学号过短被拒"
expect_ne "$(post /api/auth/stu-login "" '{"stuNo":"中文不合规"}' | code_of)" "0" "非法学号被拒"

# 越权：普通用户访问管理员接口
expect "$(get '/api/admin/overview' "$UT" | code_of)" "403" "用户访问管理后台被拒(403)"
expect "$(get '/api/merchant/orders' "$RT" | code_of)" "403" "骑手访问商家接口被拒(403)"
expect_ne "$(get '/api/orders/' '' | code_of)" "0" "无 token 访问订单被拒"

# ================================================================
step "B. 用户资料"
# ----------------------------------------------------------------
expect "$(get /api/user/profile "$UT" | code_of)" "0" "读取用户资料"
NP="昵称$RUN_ID"
R=$(put /api/user/profile "$UT" "{\"nickname\":\"$NP\"}")
expect "$(echo "$R" | code_of)" "0" "更新用户资料"
GOT=$(get /api/user/profile "$UT" | "$PY" -c "import sys,json;print(json.load(sys.stdin)['data'].get('nickname'))")
[ "$GOT" = "$NP" ] && ok "资料更新生效" || bad "资料未生效 期望=$NP 实际=$GOT"
expect_ne "$(post /api/user/phone "$UT" '{"code":"123"}' | code_of)" "0" "非法手机号被拒"

# ================================================================
step "C. 身份核验"
# ----------------------------------------------------------------
expect "$(get /api/identity/config | code_of)" "0" "身份核验配置"
expect "$(get /api/identity/status "$UT" | code_of)" "0" "身份核验状态"
R=$(post /api/identity/verify "$UT" '{"stuNo":"20219999999"}')
expect_in "$(echo "$R" | code_of)" "0,1001" "提交学号核验（开关关闭时允许）"

# ================================================================
step "D. 地址管理"
# ----------------------------------------------------------------
R=$(post /api/addresses "$UT" "{\"campus\":1,\"detail\":\"全量测试地址$RUN_ID\",\"lng\":116.019555,\"lat\":36.428891,\"isDefault\":0}")
AID=$(echo "$R" | jq_get "['data']['id']")
expect "$(echo "$R" | code_of)" "0" "新增地址"
[ -n "$AID" ] && ok "地址ID=$AID" || bad "未返回地址ID"

L=$(get /api/addresses "$UT")
CNT=$(echo "$L" | "$PY" -c "import sys,json;d=json.load(sys.stdin)['data'];print(len(d) if isinstance(d,list) else d.get('total',0))")
[ "$CNT" -ge 1 ] && ok "地址列表($CNT 条)" || bad "地址列表为空"

expect "$(put "/api/addresses/$AID" "$UT" '{"campus":1,"detail":"改过的地址","lng":116.0196,"lat":36.4289,"isDefault":0}' | code_of)" "0" "修改地址"
expect "$(post /api/addresses/parse "$UT" '{"text":"聊城大学东校区3号宿舍楼502","lng":116.0195,"lat":36.4288}' | code_of)" "0" "地址粘贴解析"
expect_ne "$(post /api/addresses "$UT" '{"campus":1}' | code_of)" "0" "地址缺必填被拒"
expect "$(del "/api/addresses/$AID" "$UT" | code_of)" "0" "删除地址"
expect_ne "$(del "/api/addresses/$AID" "$UT" | code_of)" "0" "重复删除地址被拒"

# ================================================================
step "E. 围栏"
# ----------------------------------------------------------------
expect "$(get /api/fence "$UT" | code_of)" "0" "围栏列表(用户侧)"
expect "$(get /api/admin/fence "$AT" | code_of)" "0" "围栏列表(管理端)"
FCNT=$(get /api/admin/fence "$AT" | "$PY" -c "import sys,json;print(len(json.load(sys.stdin)['data']))")
[ "$FCNT" -ge 1 ] && ok "围栏数量=$FCNT" || bad "围栏为空"

# ================================================================
step "F. 店铺与商品（用户侧）"
# ----------------------------------------------------------------
expect "$(get /api/categories "$UT" | code_of)" "0" "分类列表"
expect "$(get /api/shops "$UT" | code_of)" "0" "店铺列表"
expect "$(get '/api/shops?campus=1' "$UT" | code_of)" "0" "按校区筛选店铺"
expect "$(get '/api/shops?keyword=%E6%8E%92%E9%AA%A8' "$UT" | code_of)" "0" "关键词搜索店铺/菜品"
expect "$(get '/api/shops?sort=distance&lng=116.019555&lat=36.428891' "$UT" | code_of)" "0" "按距离排序"
expect "$(get /api/shops/1 "$UT" | code_of)" "0" "店铺详情"
expect "$(get /api/shops/1/products "$UT" | code_of)" "0" "店铺商品列表"
expect "$(get /api/specials "$UT" | code_of)" "0" "限时特价"
expect_ne "$(get /api/shops/999999 "$UT" | code_of)" "0" "不存在店铺被拒"
expect "$(get /api/banners "$UT" | code_of)" "0" "Banner 列表"
expect "$(get /api/announcements "$UT" | code_of)" "0" "公告列表"

# ================================================================
step "G. 购物车算价（含规格/起送/优惠券）"
# ----------------------------------------------------------------
R=$(post /api/cart/calculate "$UT" '{"shopId":1,"items":[{"productId":2,"qty":2}]}')
expect "$(echo "$R" | code_of)" "0" "普通算价"
TA=$(echo "$R" | jq_get "['data']['totalAmount']")
[ "$TA" -gt 0 ] && ok "算价金额=$TA 分" || bad "算价金额异常"
expect "$(post /api/cart/calculate "$UT" '{"shopId":1,"items":[]}' | code_of)" "1001" "空购物车被拒"
expect_ne "$(post /api/cart/calculate "$UT" '{"shopId":1,"items":[{"productId":999999,"qty":1}]}' | code_of)" "0" "不存在商品被拒"

SKU_LINE=$(curl -s "$BASE/api/shops/1" -H "Authorization: Bearer $UT" | "$PY" -c "
import sys,json
d=json.load(sys.stdin)['data']
p=next((x for x in d['products'] if x.get('hasSku')==1 and x.get('skus')), None)
print(f\"{p['id']} {p['skus'][0]['id']} {p['skus'][0]['price']}\" if p else '')")
if [ -n "$SKU_LINE" ]; then
  set -- $SKU_LINE; SPID=$1; SSID=$2; SPRICE=$3
  expect "$(post /api/cart/calculate "$UT" "{\"shopId\":1,\"items\":[{\"productId\":$SPID,\"skuId\":$SSID,\"qty\":2}]}" | code_of)" "0" "规格算价"
  GG=$(post /api/cart/calculate "$UT" "{\"shopId\":1,\"items\":[{\"productId\":$SPID,\"skuId\":$SSID,\"qty\":2}]}" | jq_get "['data']['goodsAmount']")
  expect "$GG" "$((SPRICE*2))" "规格价金额正确($SPRICE×2)"
  expect "$(post /api/cart/calculate "$UT" "{\"shopId\":1,\"items\":[{\"productId\":$SPID,\"qty\":2}]}" | code_of)" "1001" "不选规格被拒"
else
  skp "无规格商品，跳过 SKU 用例"
fi

# ================================================================
step "H. 优惠券"
# ----------------------------------------------------------------
expect "$(get '/api/coupons/available?shopId=1' "$UT" | code_of)" "0" "可领券列表"
CID=$(get '/api/coupons/available?shopId=1' "$UT" | "$PY" -c "
import sys,json
d=json.load(sys.stdin)['data']
print(next((c['id'] for c in d), ''))")
if [ -n "$CID" ]; then
  R=$(post "/api/coupons/$CID/claim" "$UT" '{}')
  expect_in "$(echo "$R" | code_of)" "0,1001" "领取优惠券(已领则1001)"
  expect "$(post "/api/coupons/$CID/claim" "$UT" '{}' | code_of)" "1001" "重复领取被拒"
  expect "$(get '/api/coupons/mine?shopId=1' "$UT" | code_of)" "0" "我的优惠券"
else
  skp "无可领券"
fi
expect_ne "$(post /api/coupons/999999/claim "$UT" '{}' | code_of)" "0" "领取不存在券被拒"

# ================================================================
step "I. 订单主流程（下单→支付→接单→出餐→抢单→取送→完成）"
# ----------------------------------------------------------------
R=$(post /api/orders "$UT" "{\"shopId\":1,\"addressId\":1,\"items\":[{\"productId\":2,\"qty\":2}],\"remark\":\"全量测试$RUN_ID\"}")
OID=$(echo "$R" | jq_get "['data']['orderId']")
expect "$(echo "$R" | code_of)" "0" "创建订单"
PAY=$(echo "$R" | jq_get "['data']['payAmount']")
ok "订单 $OID 实付 $PAY 分"

expect "$(get "/api/orders/$OID" "$UT" | code_of)" "0" "订单详情"
expect "$(get /api/orders "$UT" | code_of)" "0" "订单列表"
expect "$(get "/api/orders/$OID/track" "$UT" | code_of)" "0" "订单追踪"
expect_ne "$(get "/api/orders/999999" "$UT" | code_of)" "0" "不存在订单被拒"

expect "$(post /api/pay/prepay "$UT" "{\"orderId\":$OID}" | code_of)" "0" "预支付"
expect "$(post /api/pay/mock-pay "$UT" "{\"orderId\":$OID}" | code_of)" "0" "模拟支付"
expect "$(post /api/pay/mock-pay "$UT" "{\"orderId\":$OID}" | code_of)" "0" "重复支付(幂等)"
expect "$(post /api/pay/sync "$UT" "{\"orderId\":$OID}" | code_of)" "0" "支付状态同步"
expect_ne "$(post /api/pay/prepay "$UT" '{"orderId":999999}' | code_of)" "0" "不存在订单预支付被拒"

# 商家侧
expect "$(get /api/merchant/orders "$MT" | code_of)" "0" "商家订单列表"
expect "$(get "/api/merchant/orders/$OID" "$MT" | code_of)" "0" "商家订单详情"
expect "$(post "/api/merchant/orders/$OID/accept" "$MT" '{}' | code_of)" "0" "商家接单"
expect_ne "$(post "/api/merchant/orders/$OID/accept" "$MT" '{}' | code_of)" "0" "重复接单被拒"
expect "$(post "/api/merchant/orders/$OID/ready" "$MT" '{}' | code_of)" "0" "商家出餐"

# 骑手侧
expect "$(get '/api/rider/pool?lng=115.9905&lat=36.4385' "$RT" | code_of)" "0" "抢单大厅"
expect "$(post "/api/rider/orders/$OID/grab" "$RT" '{}' | code_of)" "0" "骑手抢单"
expect_ne "$(post "/api/rider/orders/$OID/grab" "$RT" '{}' | code_of)" "0" "重复抢单被拒"
expect "$(post "/api/rider/orders/$OID/pickup" "$RT" '{}' | code_of)" "1001" "无照片取餐被拒"
expect "$(post "/api/rider/orders/$OID/pickup" "$RT" '{"photo":"https://e.com/p.jpg"}' | code_of)" "0" "拍照取餐"
expect "$(post /api/rider/location "$RT" '{"lng":115.9902,"lat":36.4381,"accuracy":12}' | code_of)" "0" "位置上报"
expect "$(post "/api/rider/orders/$OID/deliver" "$RT" '{"photo":"https://e.com/d.jpg"}' | code_of)" "0" "送达"
ST=$(get "/api/orders/$OID" "$UT" | jq_get "['data']['status']")
expect "$ST" "50" "订单已完成"

# 确认收货（已完成的单）
R=$(post "/api/orders/$OID/confirm" "$UT" '{}')
expect_in "$(echo "$R" | code_of)" "0,1001,2000" "确认收货(已完成单幂等或被拒)"

# 结算刚完成的订单，让商家/骑手钱包有余额。
# 干净库初始钱包为 0，若不结算，后面的提现用例只能跳过（提现是资金安全关键路径，必须覆盖）。
SETTLE_SID=$(get '/api/admin/settlements?page=1&size=10' "$AT" | "$PY" -c "
import sys,json
try:
    d=json.load(sys.stdin)['data']
    lst=d['list'] if isinstance(d,dict) else d
    print(next((s['id'] for s in lst if s.get('status')==0), ''))
except Exception: print('')")
# 把所有待结算单都结掉：骑手单笔约 175 分，需累计到 1000 才能覆盖提现路径
if [ -n "$SETTLE_SID" ]; then
  SETTLED=0
  for SID in $(get '/api/admin/settlements?page=1&size=50' "$AT" | "$PY" -c "
import sys,json
d=json.load(sys.stdin)['data']
lst=d['list'] if isinstance(d,dict) else d
print(' '.join(str(s['id']) for s in lst if s.get('status')==0))"); do
    post "/api/admin/settlements/$SID/settle" "$AT" '{}' >/dev/null
    SETTLED=$((SETTLED+1))
  done
  ok "已完成 $SETTLED 笔结算入钱包"
else
  skp "没有待结算单，提现用例可能因余额为 0 跳过"
fi

# ================================================================
step "J. 取消 / 拒单 / 售后"
# ----------------------------------------------------------------
# 未支付订单可取消
O2=$(post /api/orders "$UT" '{"shopId":1,"addressId":1,"items":[{"productId":2,"qty":1}]}' | jq_get "['data']['orderId']")
expect "$(post "/api/orders/$O2/cancel" "$UT" '{"reason":"测试取消"}' | code_of)" "0" "未支付订单取消"
expect_ne "$(post "/api/orders/$O2/cancel" "$UT" '{"reason":"再取消"}' | code_of)" "0" "重复取消被拒"

# 商家拒单
O3=$(post /api/orders "$UT" '{"shopId":1,"addressId":1,"items":[{"productId":2,"qty":1}]}' | jq_get "['data']['orderId']")
post /api/pay/prepay "$UT" "{\"orderId\":$O3}" >/dev/null
post /api/pay/mock-pay "$UT" "{\"orderId\":$O3}" >/dev/null
expect "$(post "/api/merchant/orders/$O3/reject" "$MT" '{"reason":"缺货"}' | code_of)" "0" "商家拒单"
# 【已验证的业务规则】拒单累计达 merchant.reject_limit(默认 3) 会自动把 biz_status 置 0
# （见 OrderService.merchantReject），即「连续拒单自动暂停营业」，属正常的保护机制。
# 每轮测试都会拒一单，多轮累积后商家变「休息中」，后续下单会返回 2003 商家休息中。
# 接口无法清零 reject_count，批量重跑前请先执行：
#   UPDATE shop SET biz_status=1, reject_count=0 WHERE id=1;
put /api/merchant/shop "$MT" '{"bizStatus":1}' >/dev/null 2>&1 || true

# 售后
AS=$(post /api/after-sales "$UT" "{\"orderId\":$OID,\"type\":1,\"reason\":\"全量测试售后$RUN_ID\",\"amount\":300}")
ASID=$(echo "$AS" | jq_get "['data']")
expect "$(echo "$AS" | code_of)" "0" "提交售后"
expect "$(get /api/after-sales/mine "$UT" | code_of)" "0" "我的售后列表"
expect "$(get "/api/after-sales/$ASID" "$UT" | code_of)" "0" "售后详情"
expect "$(get /api/merchant/after-sales "$MT" | code_of)" "0" "商家售后列表"
expect "$(get '/api/admin/after-sales?page=1&size=5' "$AT" | code_of)" "0" "后台售后列表"
expect "$(get "/api/admin/after-sales/$ASID" "$AT" | code_of)" "0" "后台售后详情"
expect "$(post "/api/merchant/after-sales/$ASID/handle" "$MT" '{"agree":true,"remark":"商家同意"}' | code_of)" "0" "商家处理售后"
expect_in "$(post "/api/admin/after-sales/$ASID/judge" "$AT" '{"approve":true,"amount":300,"liableParty":1,"remark":"全量仲裁"}' | code_of)" "0,2000" "后台仲裁退款(商家已处理则2000)"

# ================================================================
step "K. 评价"
# ----------------------------------------------------------------
R=$(post /api/reviews "$UT" "{\"orderId\":$OID,\"shopScore\":5,\"riderScore\":5,\"content\":\"全量测试$RUN_ID\"}")
expect "$(echo "$R" | code_of)" "0" "提交评价"
expect "$(post /api/reviews "$UT" "{\"orderId\":$OID,\"shopScore\":4}" | code_of)" "2000" "重复评价被拒"
expect_ne "$(post /api/reviews "$UT" '{"orderId":999999,"shopScore":5}' | code_of)" "0" "评价不存在订单被拒"
expect "$(get /api/reviews/mine "$UT" | code_of)" "0" "我的评价"
expect "$(get "/api/reviews/order/$OID" "$UT" | code_of)" "0" "按订单查评价"
expect "$(get /api/shops/1/reviews "$UT" | code_of)" "0" "店铺评价列表"
expect "$(get /api/merchant/reviews "$MT" | code_of)" "0" "商家评价列表"
RID=$(get /api/merchant/reviews "$MT" | "$PY" -c "
import sys,json
d=json.load(sys.stdin)['data']
lst=d['list'] if isinstance(d,dict) else d
print(lst[0]['id'] if lst else '')")
if [ -n "$RID" ]; then
  expect "$(post "/api/merchant/reviews/$RID/reply" "$MT" '{"reply":"谢谢支持"}' | code_of)" "0" "商家回复评价"
else skp "无评价可回复"; fi

# ================================================================
step "L. 收藏 / 反馈 / 公告 / Banner 管理"
# ----------------------------------------------------------------
expect "$(post /api/favorites/1/toggle "$UT" '{}' | code_of)" "0" "收藏切换"
expect "$(get /api/favorites "$UT" | code_of)" "0" "收藏列表"
expect "$(get '/api/favorites/check?shopId=1' "$UT" | code_of)" "0" "收藏状态检查"
expect "$(del /api/favorites/1 "$UT" | code_of)" "0" "取消收藏"

expect "$(post /api/feedback "$UT" "{\"type\":1,\"content\":\"全量测试反馈$RUN_ID\",\"contact\":\"138****0000\"}" | code_of)" "0" "提交反馈"
expect "$(get /api/feedback/mine "$UT" | code_of)" "0" "我的反馈"
expect "$(get '/api/admin/feedbacks?page=1&size=5' "$AT" | code_of)" "0" "后台反馈列表"

expect "$(get /api/admin/announcements "$AT" | code_of)" "0" "后台公告列表"
AR=$(post /api/admin/announcements "$AT" "{\"title\":\"全量公告$RUN_ID\",\"content\":\"内容\",\"status\":1}")
ANNID=$(echo "$AR" | new_id)
expect "$(echo "$AR" | code_of)" "0" "新增公告"
if [ -n "$ANNID" ]; then
  expect "$(put "/api/admin/announcements/$ANNID" "$AT" "{\"title\":\"改后公告$RUN_ID\",\"content\":\"改\",\"status\":1}" | code_of)" "0" "修改公告"
  expect "$(put "/api/admin/announcements/$ANNID/status" "$AT" '{"status":0}' | code_of)" "0" "公告上下架"
  expect "$(del "/api/admin/announcements/$ANNID" "$AT" | code_of)" "0" "删除公告"
fi

expect "$(get /api/admin/banners "$AT" | code_of)" "0" "后台 Banner 列表"
BR=$(post /api/admin/banners "$AT" "{\"title\":\"全量Banner$RUN_ID\",\"image\":\"/uploads/x.jpg\",\"linkType\":1,\"sort\":9,\"status\":1}")
BID=$(echo "$BR" | new_id)
expect "$(echo "$BR" | code_of)" "0" "新增 Banner"
if [ -n "$BID" ]; then
  expect "$(put "/api/admin/banners/$BID" "$AT" '{"title":"改后Banner","image":"/uploads/x.jpg","linkType":1,"sort":9,"status":1}' | code_of)" "0" "修改 Banner"
  expect "$(put "/api/admin/banners/$BID/status" "$AT" '{"status":0}' | code_of)" "0" "Banner 上架/下架"
  expect "$(del "/api/admin/banners/$BID" "$AT" | code_of)" "0" "删除 Banner"
fi

# ================================================================
step "M. 商家入驻与店铺管理"
# ----------------------------------------------------------------
expect "$(get /api/merchant/status "$MT" | code_of)" "0" "商家入驻状态"
expect "$(get /api/merchant/shop "$MT" | code_of)" "0" "商家店铺信息"
expect "$(put /api/merchant/shop "$MT" '{"notice":"全量测试公告","openTime":"09:00-21:00"}' | code_of)" "0" "更新店铺设置"
expect "$(get /api/merchant/categories "$MT" | code_of)" "0" "菜品分类列表"
CR=$(post /api/merchant/categories "$MT" "{\"name\":\"测试分类$RUN_ID\",\"sort\":99}")
CATID=$(echo "$CR" | new_id)
expect "$(echo "$CR" | code_of)" "0" "新增菜品分类"
if [ -n "$CATID" ]; then
  expect "$(put "/api/merchant/categories/$CATID" "$MT" '{"name":"改名分类","sort":98}' | code_of)" "0" "修改分类"
  expect "$(del "/api/merchant/categories/$CATID" "$MT" | code_of)" "0" "删除分类"
fi

expect "$(get /api/merchant/products "$MT" | code_of)" "0" "菜品列表"
PR=$(post /api/merchant/products "$MT" "{\"name\":\"测试菜品$RUN_ID\",\"price\":999,\"stock\":50,\"categoryId\":1,\"status\":1}")
PRID=$(echo "$PR" | new_id)
expect "$(echo "$PR" | code_of)" "0" "新增菜品"
if [ -n "$PRID" ]; then
  expect "$(put "/api/merchant/products/$PRID" "$MT" '{"name":"改名菜品","price":888,"stock":40,"status":1}' | code_of)" "0" "修改菜品"
  expect "$(get "/api/merchant/products/$PRID/skus" "$MT" | code_of)" "0" "菜品规格列表"
  SR=$(post "/api/merchant/products/$PRID/skus" "$MT" '{"name":"测试规格","price":1200,"stock":10,"status":1}')
  SKID=$(echo "$SR" | new_id)
  expect "$(echo "$SR" | code_of)" "0" "新增规格"
  if [ -n "$SKID" ]; then
    expect "$(put "/api/merchant/skus/$SKID" "$MT" '{"name":"改名规格","price":1300,"stock":8,"status":1}' | code_of)" "0" "修改规格"
    expect "$(del "/api/merchant/skus/$SKID" "$MT" | code_of)" "0" "删除规格"
  fi
fi
expect "$(get /api/merchant/stock-alerts "$MT" | code_of)" "0" "库存预警"
expect_ne "$(post /api/merchant/products "$MT" '{"name":"","price":-1}' | code_of)" "0" "非法菜品被拒"

# ================================================================
step "N. 商家资金"
# ----------------------------------------------------------------
expect "$(get /api/merchant/wallet "$MT" | code_of)" "0" "商家钱包"
expect "$(get /api/merchant/summary "$MT" | code_of)" "0" "商家营收汇总"
expect "$(get '/api/merchant/statements?page=1&size=5' "$MT" | code_of)" "0" "商家对账单"
expect "$(get /api/merchant/withdrawals "$MT" | code_of)" "0" "商家提现记录"
BAL=$(get /api/merchant/wallet "$MT" | jq_get "['data']['balance']")
MINW=$(get /api/merchant/wallet "$MT" | jq_get "['data']['minWithdraw']")
expect "$(post /api/merchant/withdrawals "$MT" "{\"amount\":$((MINW-1))}" | code_of)" "1001" "低于门槛提现被拒"
if [ "$BAL" -ge "$MINW" ]; then
  WID=$(post /api/merchant/withdrawals "$MT" "{\"amount\":$MINW}" | jq_get "['data']")
  [ -n "$WID" ] && ok "商家提现申请#$WID" || bad "商家提现申请失败"
  if [ -n "$WID" ]; then
    expect "$(post "/api/admin/withdrawals/$WID/audit" "$AT" '{"pass":true}' | code_of)" "0" "后台审核打款"
  fi
else skp "商家余额不足提现 ($BAL<$MINW)"; fi

# ================================================================
step "O. 骑手"
# ----------------------------------------------------------------
expect "$(get /api/rider/status "$RT" | code_of)" "0" "骑手入驻状态"
expect "$(get /api/rider/profile "$RT" | code_of)" "0" "骑手资料"
expect "$(put /api/rider/settings "$RT" '{"workStatus":1,"maxConcurrent":3}' | code_of)" "0" "骑手设置/接单开关"
expect "$(get /api/rider/orders "$RT" | code_of)" "0" "我的配送"
expect "$(get /api/rider/incidents "$RT" | code_of)" "0" "配送异常记录"
expect "$(get /api/rider/dispatched "$RT" | code_of)" "0" "派给我的单"
expect "$(get /api/rider/wallet "$RT" | code_of)" "0" "骑手钱包"
expect "$(get /api/rider/summary "$RT" | code_of)" "0" "骑手收益汇总"
expect "$(get '/api/rider/settlements?page=1&size=5' "$RT" | code_of)" "0" "骑手佣金明细"
expect "$(get /api/rider/penalties "$RT" | code_of)" "0" "骑手处罚记录"
expect "$(get /api/rider/withdrawals "$RT" | code_of)" "0" "骑手提现记录"
# 骑手单笔配送收入约 175 分，门槛 1000 分 → 需累计 6 单。
# 这里补跑几单（真实业务路径：下单→支付→接单→出餐→抢单→取送→结算），
# 让骑手提现路径也能被覆盖，而不是简单跳过。
RBAL=$(get /api/rider/wallet "$RT" | jq_get "['data']['balance']")
if [ "$RBAL" -lt 1000 ]; then
  for i in 1 2 3 4 5 6; do
    RW=$(post /api/orders "$UT" '{"shopId":1,"addressId":1,"items":[{"productId":2,"qty":1}]}' | "$PY" -c "
import sys,json
try: print((json.load(sys.stdin).get('data') or {}).get('orderId',''))
except Exception: print('')")
    [ -z "$RW" ] && break
    post /api/pay/prepay "$UT" "{\"orderId\":$RW}" >/dev/null
    post /api/pay/mock-pay "$UT" "{\"orderId\":$RW}" >/dev/null
    post "/api/merchant/orders/$RW/accept" "$MT" '{}' >/dev/null
    post "/api/merchant/orders/$RW/ready" "$MT" '{}' >/dev/null
    post "/api/rider/orders/$RW/grab" "$RT" '{}' >/dev/null
    post "/api/rider/orders/$RW/pickup" "$RT" '{"photo":"https://e.com/p.jpg"}' >/dev/null
    post "/api/rider/orders/$RW/deliver" "$RT" '{"photo":"https://e.com/d.jpg"}' >/dev/null
    for SID in $(get '/api/admin/settlements?page=1&size=50' "$AT" | "$PY" -c "
import sys,json
d=json.load(sys.stdin)['data']
lst=d['list'] if isinstance(d,dict) else d
print(' '.join(str(s['id']) for s in lst if s.get('status')==0))"); do
      post "/api/admin/settlements/$SID/settle" "$AT" '{}' >/dev/null
    done
    RBAL=$(get /api/rider/wallet "$RT" | jq_get "['data']['balance']")
    [ "$RBAL" -ge 1000 ] && break
  done
  ok "补跑配送单后骑手余额=$RBAL 分"
fi
RBAL=$(get /api/rider/wallet "$RT" | jq_get "['data']['balance']")
if [ "$RBAL" -ge 1000 ]; then
  RWID=$(post /api/rider/withdrawals "$RT" '{"amount":1000}' | jq_get "['data']")
  [ -n "$RWID" ] && ok "骑手提现申请#$RWID" || bad "骑手提现申请失败"
  if [ -n "$RWID" ]; then
    expect "$(post "/api/admin/withdrawals/$RWID/audit" "$AT" '{"pass":true}' | code_of)" "0" "骑手提现审核打款"
  fi
else
  skp "骑手余额不足 ($RBAL<1000)，提现路径未覆盖"
fi

# 骑手取消配送单（另造一单）
# 注意：若上一轮遗留「未支付订单过多」或商家恰好休息，下单会失败，
# 这里打印真实返回，避免只看到 404 却不知根因。
O4_RESP=$(post /api/orders "$UT" '{"shopId":1,"addressId":1,"items":[{"productId":2,"qty":1}]}')
O4=$(echo "$O4_RESP" | "$PY" -c "
import sys,json
try: print((json.load(sys.stdin).get('data') or {}).get('orderId',''))
except Exception: print('')")
if [ -z "$O4" ] || [ "$O4" = "None" ]; then
  bad "造配送单失败：$(echo "$O4_RESP" | head -c 120)"
else
  post /api/pay/prepay "$UT" "{\"orderId\":$O4}" >/dev/null
  post /api/pay/mock-pay "$UT" "{\"orderId\":$O4}" >/dev/null
  post "/api/merchant/orders/$O4/accept" "$MT" '{}' >/dev/null
  post "/api/merchant/orders/$O4/ready" "$MT" '{}' >/dev/null
  expect "$(post "/api/rider/orders/$O4/grab" "$RT" '{}' | code_of)" "0" "骑手接单(取消用例)"
  expect "$(post "/api/rider/orders/$O4/incident" "$RT" '{"type":1,"remark":"全量测试异常"}' | code_of)" "0" "配送异常上报"
  expect "$(post "/api/rider/orders/$O4/cancel" "$RT" '{"reason":"车辆故障"}' | code_of)" "0" "骑手取消配送"
fi

# ================================================================
step "P. 管理后台（各模块）"
# ----------------------------------------------------------------
for ep in \
  '/api/admin/overview' \
  '/api/admin/orders?page=1&size=5' \
  '/api/admin/shops?page=1&size=5' \
  '/api/admin/riders?page=1&size=5' \
  '/api/admin/users?page=1&size=5' \
  '/api/admin/settlements?page=1&size=5' \
  '/api/admin/configs' \
  '/api/admin/accounts/roles' \
  '/api/admin/stats/ranking' \
  '/api/admin/stats/rates' \
  '/api/admin/stats/trend' \
  '/api/admin/finance/overview' \
  '/api/admin/finance/flows?page=1&size=5' \
  '/api/admin/penalties' \
  '/api/admin/reviews?page=1&size=5' \
  '/api/admin/notify-logs?page=1&size=5' ; do
  expect "$(get "$ep" "$AT" | code_of)" "0" "GET $ep"
done

expect "$(get /api/admin/orders/export "$AT" | head -c 200 | grep -q 'code' && echo NONCE || echo CSV)" "CSV" "订单导出返回文件"
expect "$(get '/api/admin/shops/1/orders?page=1&size=5' "$AT" | code_of)" "0" "后台单店订单"
expect "$(get '/api/admin/shops/1/products' "$AT" | code_of)" "0" "后台单店菜品"
expect "$(get '/api/admin/shops/1/revenue' "$AT" | code_of)" "0" "后台单店营收"
expect "$(get '/api/admin/users/3/orders?page=1&size=5' "$AT" | code_of)" "0" "后台单用户订单"
expect "$(post /api/admin/pay-config/test "$AT" '{}' | code_of)" "0" "支付配置自检(POST)"

# 配置读写
expect "$(put /api/admin/configs "$AT" '{"key":"settle.min_withdraw","value":"1000"}' | code_of)" "0" "修改系统配置"

# 菜品下架 / 恢复
expect "$(post /api/admin/products/4/offline "$AT" '{}' | code_of)" "0" "后台强制下架菜品"
# 注意：上面的 admin 强制下架会改商品状态，必须恢复，否则后续用例会因「商品已下架」失败
post "/api/admin/products/4/online" "$AT" '{}' >/dev/null 2>&1 || \
  put /api/merchant/products/4 "$MT" '{"status":1}' >/dev/null 2>&1 || true

# 后台冻结 / 解冻店铺（语义：只动 已通过↔已冻结；解冻后 biz_status 复位为「休息」，
# 由商家自己开张——这是设计如此，所以这里要让商家重新营业）
expect "$(post /api/admin/shops/1/freeze "$AT" '{"frozen":true}' | code_of)" "0" "后台冻结店铺"
expect "$(post /api/admin/shops/1/freeze "$AT" '{"frozen":false}' | code_of)" "0" "后台解冻店铺"
put /api/merchant/shop "$MT" '{"bizStatus":1}' >/dev/null 2>&1 || true

# ================================================================
# ================================================================
step "R. 后台角色权限隔离"
# ----------------------------------------------------------------
# 四个内置角色：SUPER(admin) / FINANCE(caiwu) / AUDITOR(shenhe) / CS(kefu)
# 规则：财务数据(含订单导出)只有 SUPER+FINANCE；审核类只有 SUPER+AUDITOR；
#       客服只能订单/售后/评价；账号/配置/围栏/支付配置只有 SUPER。
role_token() {
  local body="$TMPD/role-$1.json"
  printf '{"username":"%s","password":"%s"}' "$1" "$ADMIN_PASSWORD" > "$body"
  curl -s -X POST "$BASE/api/admin/login" -H 'Content-Type: application/json' \
    --data-binary "@$body" | "$PY" -c "
import sys,json
try:
  d=json.load(sys.stdin); print((d.get('data') or {}).get('token',''))
except Exception: print('')"
}
KEFU_T=$(role_token kefu)
CAIWU_T=$(role_token caiwu)
SHENHE_T=$(role_token shenhe)

if [ -n "$KEFU_T" ]; then
  # 客服：可以看概览和订单，不能碰财务/导出/配置
  expect "$(get /api/admin/overview "$KEFU_T" | code_of)" "0" "客服可看概览"
  expect "$(get '/api/admin/orders?page=1&size=3' "$KEFU_T" | code_of)" "0" "客服可查订单"
  expect "$(get /api/admin/finance/overview "$KEFU_T" | code_of)" "403" "客服不能看财务总览"
  expect "$(get /api/admin/orders/export "$KEFU_T" | code_of)" "403" "客服不能导出订单财务"
  expect "$(get /api/admin/configs "$KEFU_T" | code_of)" "403" "客服不能改平台配置"
else
  skp "kefu 账号不可用，跳过客服权限用例"
fi

if [ -n "$CAIWU_T" ]; then
  expect "$(get /api/admin/finance/overview "$CAIWU_T" | code_of)" "0" "财务可看财务总览"
  expect "$(get '/api/admin/shops?page=1&size=2' "$CAIWU_T" | code_of)" "403" "财务不能看商家列表"
else
  skp "caiwu 账号不可用，跳过财务权限用例"
fi

if [ -n "$SHENHE_T" ]; then
  expect "$(get '/api/admin/shops?page=1&size=2' "$SHENHE_T" | code_of)" "0" "审核可看商家列表"
  expect "$(get /api/admin/finance/overview "$SHENHE_T" | code_of)" "403" "审核不能看财务总览"
else
  skp "shenhe 账号不可用，跳过审核权限用例"
fi

# ================================================================
step "Q. 通知 / 上传 / 支付回调"
# ----------------------------------------------------------------
expect "$(get /api/notify/templates "$UT" | code_of)" "0" "订阅消息模板"
expect "$(get '/api/admin/notify-logs?page=1&size=5' "$AT" | code_of)" "0" "消息发送日志"
expect_ne "$(post /api/upload '' '{}' | code_of)" "0" "空上传被拒"

# 上传鉴权与真实上传：未登录 401；带 token + 合法 PNG 成功且可访问
PNGDIR="$TMPD/upload-$$"; mkdir -p "$PNGDIR" 2>/dev/null || true
PNGF="$PNGDIR/t.png"
printf '\x89PNG\r\n\x1a\n' > "$PNGF" 2>/dev/null || true
expect "$(curl -s -X POST "$BASE/api/upload" -F "file=@$PNGF" | code_of)" "401" "未登录上传被拒"
UP=$(curl -s -X POST "$BASE/api/upload" -H "Authorization: Bearer $UT" -F "file=@$PNGF")
expect "$(echo "$UP" | code_of)" "0" "带 token 上传成功"
UPURL=$(echo "$UP" | "$PY" -c "
import sys,json
d=json.load(sys.stdin)
print((d.get('data') or {}).get('path','') if d.get('code')==0 else '')")
if [ -n "$UPURL" ]; then
  expect "$(curl -s -o /dev/null -w '%{http_code}' "$BASE$UPURL")" "200" "上传文件可访问"
fi

expect_ne "$(post /api/pay/notify '' '{}' | code_of)" "0" "伪造支付回调被拒"
expect_ne "$(post /api/pay/refund-notify '' '{}' | code_of)" "0" "伪造退款回调被拒"
expect_ne "$(post /api/pay/transfer-notify '' '{}' | code_of)" "0" "伪造转账回调被拒"

# 越权退款：用别人 token
ATT=$(post /api/auth/mock-login "" "{\"openid\":\"attacker-$RUN_ID\",\"role\":\"USER\"}" | jq_get "['data']['token']")
expect "$(post /api/pay/refund "$ATT" "{\"orderId\":$OID,\"reason\":\"hack\"}" | code_of)" "404" "越权退款被拒(404)"

echo
echo "==============================================="
printf " 结果: \033[32m通过 %d\033[0m  \033[31m失败 %d\033[0m  \033[33m跳过 %d\033[0m\n" "$PASS" "$FAIL" "$SKIP"
if [ "$FAIL" -gt 0 ]; then
  printf "\n\033[31m失败清单:\033[0m\n"
  for f in "${FAILED[@]}"; do echo "  - $f"; done
fi
echo "==============================================="
[ "$FAIL" -eq 0 ] && exit 0 || exit 1
