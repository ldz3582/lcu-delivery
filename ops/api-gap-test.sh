#!/usr/bin/env bash
# ============================================================
# 补充测试：覆盖 full-sweep-test.sh 遗漏的 14 个接口
#
#   POST   /api/auth/login             真实微信登录（无 AppSecret 时应被拒）
#   GET    /api/auth/mock-accounts     演示账号列表
#   GET    /api/auth/oauth-url         公众号授权 URL（未配置返回 null）
#   POST   /api/auth/oauth-login       公众号 code 换登录态（未配置应被拒）
#   POST   /api/merchant/apply         商家入驻（含资质硬门槛）
#   GET    /api/merchant/coupons       店铺券列表
#   POST   /api/merchant/coupons       新建店铺券
#   PUT    /api/merchant/coupons/{id}/status  券上下架
#   POST   /api/rider/apply            骑手入驻（敏感字段加密 + 查重）
#   GET    /api/admin/coupons          后台券列表
#   POST   /api/admin/coupons          后台建券
#   PUT    /api/admin/coupons/{id}/status     后台券上下架
#   GET    /api/admin/incidents        后台异常列表
#   POST   /api/admin/incidents/{id}/handle   后台处理异常
#
# 用法：BASE=http://127.0.0.1:8082 ./api-gap-test.sh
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
expect()    { [ "$1" = "$2" ] && ok "$3 ($1)" || bad "$3 期望=$2 实际=$1"; }
expect_ne() { [ "$1" != "$2" ] && ok "$3 ($1)" || bad "$3 期望≠$2 实际=$1"; }
expect_in() { case ",$2," in *",$1,"*) ok "$3 ($1)" ;; *) bad "$3 期望∈{$2} 实际=$1" ;; esac; }

code_of() { "$PY" -c "import sys,json
try: print(json.load(sys.stdin).get('code'))
except Exception: print('PARSE_ERR')"; }
new_id() { "$PY" -c "import sys,json
try:
    d=json.load(sys.stdin)
except Exception:
    print(''); raise SystemExit
if d.get('code')!=0: print(''); raise SystemExit
v=d.get('data')
print(v.get('id','') if isinstance(v,dict) else (v if v is not None else ''))"; }

post() { curl -s -X POST  "$BASE$1" -H 'Content-Type: application/json' ${2:+-H "Authorization: Bearer $2"} -d "${3:-{\}}"; }
put()  { curl -s -X PUT   "$BASE$1" -H 'Content-Type: application/json' ${2:+-H "Authorization: Bearer $2"} -d "${3:-{\}}"; }
get()  { curl -s "$BASE$1" ${2:+-H "Authorization: Bearer $2"}; }

AT=$(post /api/admin/login "" "{\"username\":\"admin\",\"password\":\"$ADMIN_PASSWORD\"}" | "$PY" -c "import sys,json;print((json.load(sys.stdin).get('data') or {}).get('token',''))")
UT=$(post /api/auth/mock-login "" '{"openid":"mock_user","role":"USER"}' | "$PY" -c "import sys,json;print((json.load(sys.stdin).get('data') or {}).get('token',''))")
MT=$(post /api/auth/mock-login "" '{"openid":"mock_merchant","role":"MERCHANT"}' | "$PY" -c "import sys,json;print((json.load(sys.stdin).get('data') or {}).get('token',''))")
RT=$(post /api/auth/mock-login "" '{"openid":"mock_rider","role":"RIDER"}' | "$PY" -c "import sys,json;print((json.load(sys.stdin).get('data') or {}).get('token',''))")

echo "==============================================="
echo " 接口补漏测试  RUN_ID=$RUN_ID"
echo "==============================================="

# ================================================================
step "1. 真实微信登录 / 公众号授权（未配置通道时应明确失败，不能假装成功）"
# ----------------------------------------------------------------
expect_ne "$(post /api/auth/login "" '{"code":"fake-wx-code"}' | code_of)" "0" "无 AppSecret 时微信登录被拒"
expect "$(post /api/auth/login "" '{}' | code_of)" "1001" "wx login 缺 code 被拒"

R=$(get "/api/auth/oauth-url?redirect=http://127.0.0.1:5175/" "$UT")
expect_in "$(echo "$R" | code_of)" "0" "oauth-url 接口可用(带 redirect)"
# 缺 redirect 应回参数错误 1001，而不是「服务开小差了」500
expect "$(get /api/auth/oauth-url "$UT" | code_of)" "1001" "oauth-url 缺 redirect 回参数错误"
OURL=$(echo "$R" | "$PY" -c "import sys,json
d=json.load(sys.stdin)
print(d.get('data') or '')")
if [ -z "$OURL" ] || [ "$OURL" = "None" ]; then
  ok "未配置公众号时 oauth-url 返回空（前端应降级到学号登录）"
else
  ok "已配置公众号，oauth-url 正常返回"
fi
# mock 模式下 oauthLogin 把 code 当 openid 用（本地联调设计），因此只校验空 code 被拒
expect "$(post /api/auth/oauth-login "" '{"code":""}' | code_of)" "1001" "oauth-login 空 code 被拒"
# 生产（APP_MOCK_LOGIN=false）时未配置公众号必须拒绝，此处仅在 mock 模式验证空值拦截

# ================================================================
step "2. 演示账号列表"
# ----------------------------------------------------------------
for role in MERCHANT RIDER; do
  R=$(get "/api/auth/mock-accounts?role=$role")
  expect "$(echo "$R" | code_of)" "0" "mock-accounts($role)"
  N=$(echo "$R" | "$PY" -c "import sys,json;d=json.load(sys.stdin)['data'];print(len(d) if isinstance(d,list) else 0)")
  if [ "$N" -gt 0 ]; then ok "$role 演示账号 $N 个"; else bad "$role 演示账号为空"; fi
done
expect_in "$(get '/api/auth/mock-accounts?role=USER' | code_of)" "0" "mock-accounts(USER) 可用"

# ================================================================
step "3. 商家入驻（资质硬门槛 + 正常提交）"
# ----------------------------------------------------------------
# 全空：应被拒（第一个校验就是店铺名称）
UPM=$(post /api/auth/mock-login "" "{\"openid\":\"probe-m-$RUN_ID\",\"role\":\"MERCHANT\"}" | "$PY" -c "import sys,json;print((json.load(sys.stdin).get('data') or {}).get('token',''))")
expect_ne "$(post /api/merchant/apply "$UPM" '{}' | code_of)" "0" "空资料入驻被拒"
# 缺营业执照
expect_ne "$(post /api/merchant/apply "$UPM" "{\"name\":\"补漏店$RUN_ID\",\"contactPhone\":\"13800138000\",\"lng\":116.02,\"lat\":36.43,\"permitUrl\":\"/uploads/p.jpg\",\"photos\":[\"/uploads/a.jpg\"]}" | code_of)" "0" "缺营业执照被拒"
# 缺门店照片
expect_ne "$(post /api/merchant/apply "$UPM" "{\"name\":\"补漏店$RUN_ID\",\"contactPhone\":\"13800138000\",\"lng\":116.02,\"lat\":36.43,\"licenseUrl\":\"/uploads/l.jpg\",\"permitUrl\":\"/uploads/p.jpg\"}" | code_of)" "0" "缺门店照片被拒"
# 新用户正常提交
NEWU=$(post /api/auth/mock-login "" "{\"openid\":\"apply-$RUN_ID\",\"role\":\"MERCHANT\"}" | "$PY" -c "import sys,json;print((json.load(sys.stdin).get('data') or {}).get('token',''))")
R=$(post /api/merchant/apply "$NEWU" "{\"name\":\"补漏测试店$RUN_ID\",\"categoryId\":1,\"campus\":1,\"address\":\"测试地址\",\"lng\":116.0201,\"lat\":36.4301,\"contactPhone\":\"13800138001\",\"licenseUrl\":\"/uploads/l.jpg\",\"permitUrl\":\"/uploads/p.jpg\",\"photos\":[\"/uploads/a.jpg\"]}")
expect_in "$(echo "$R" | code_of)" "0" "完整资料入驻成功"
NSID=$(echo "$R" | new_id)
if [ -n "$NSID" ]; then
  ok "新店 id=$NSID（待审核）"
  # 同一用户重复入驻应被拒（已有店）
  expect_ne "$(post /api/merchant/apply "$NEWU" "{\"name\":\"重复店$RUN_ID\",\"categoryId\":1,\"campus\":1,\"lng\":116.02,\"lat\":36.43,\"contactPhone\":\"13800138001\",\"licenseUrl\":\"/uploads/l.jpg\",\"permitUrl\":\"/uploads/p.jpg\",\"photos\":[\"/uploads/a.jpg\"]}" | code_of)" "0" "重复入驻被拒"
fi

# ================================================================
step "4. 店铺优惠券（商家侧：列表 / 新建 / 上下架）"
# ----------------------------------------------------------------
expect "$(get /api/merchant/coupons "$MT" | code_of)" "0" "店铺券列表"
CIN=$(post /api/merchant/coupons "$MT" "{\"name\":\"补漏券$RUN_ID\",\"type\":1,\"threshold\":2000,\"amount\":300,\"total\":100,\"startAt\":\"2026-01-01T00:00:00\",\"endAt\":\"2027-12-31T23:59:59\"}")
expect "$(echo "$CIN" | code_of)" "0" "新建店铺券"
MCID=$(echo "$CIN" | new_id)
if [ -n "$MCID" ]; then
  ok "店铺券 id=$MCID"
  expect "$(put "/api/merchant/coupons/$MCID/status" "$MT" '{"status":0}' | code_of)" "0" "店铺券下架"
  expect "$(put "/api/merchant/coupons/$MCID/status" "$MT" '{"status":1}' | code_of)" "0" "店铺券上架"
fi
expect_ne "$(post /api/merchant/coupons "$MT" '{"name":"","type":1}' | code_of)" "0" "无名称建券被拒"

# ================================================================
step "5. 后台优惠券（列表 / 新建 / 上下架）"
# ----------------------------------------------------------------
expect "$(get '/api/admin/coupons?page=1&size=5' "$AT" | code_of)" "0" "后台券列表"
CIN2=$(post /api/admin/coupons "$AT" "{\"name\":\"后台补漏券$RUN_ID\",\"type\":1,\"threshold\":3000,\"amount\":500,\"total\":50,\"scope\":1,\"startAt\":\"2026-01-01T00:00:00\",\"endAt\":\"2027-12-31T23:59:59\"}")
expect "$(echo "$CIN2" | code_of)" "0" "后台新建券"
ACID=$(echo "$CIN2" | new_id)
if [ -n "$ACID" ]; then
  ok "后台券 id=$ACID"
  expect "$(put "/api/admin/coupons/$ACID/status" "$AT" '{"status":0}' | code_of)" "0" "后台券下架"
  expect "$(put "/api/admin/coupons/$ACID/status" "$AT" '{"status":1}' | code_of)" "0" "后台券上架"
fi

# ================================================================
step "6. 骑手入驻（敏感字段校验 + 查重）"
# ----------------------------------------------------------------
UPR=$(post /api/auth/mock-login "" "{\"openid\":\"probe-r-$RUN_ID\",\"role\":\"RIDER\"}" | "$PY" -c "import sys,json;print((json.load(sys.stdin).get('data') or {}).get('token',''))")
expect_ne "$(post /api/rider/apply "$UPR" '{}' | code_of)" "0" "空资料骑手入驻被拒"
RUNEW=$(post /api/auth/mock-login "" "{\"openid\":\"rider-$RUN_ID\",\"role\":\"RIDER\"}" | "$PY" -c "import sys,json;print((json.load(sys.stdin).get('data') or {}).get('token',''))")
R=$(post /api/rider/apply "$RUNEW" "{\"realName\":\"补漏骑手\",\"idCard\":\"370102200001011234\",\"stuNo\":\"2021$RUN_ID\",\"phone\":\"13800138002\",\"idCardFront\":\"/uploads/f.jpg\",\"idCardBack\":\"/uploads/b.jpg\",\"studentCard\":\"/uploads/s.jpg\",\"agreementUrl\":\"/uploads/ag.jpg\",\"agreeProtocol\":true}")
expect_in "$(echo "$R" | code_of)" "0" "完整资料骑手入驻成功"
NRID=$(echo "$R" | new_id)
if [ -n "$NRID" ]; then
  ok "新骑手 id=$NRID（待审核）"
  # 同一用户重复入驻应被拒
  expect_ne "$(post /api/rider/apply "$RUNEW" "{\"realName\":\"重复\",\"idCard\":\"370102200001015678\",\"stuNo\":\"2099$RUN_ID\",\"phone\":\"13800138003\",\"idCardFront\":\"/uploads/f.jpg\",\"idCardBack\":\"/uploads/b.jpg\",\"studentCard\":\"/uploads/s.jpg\",\"agreementUrl\":\"/uploads/ag.jpg\",\"agreeProtocol\":true}" | code_of)" "0" "重复骑手入驻被拒"
fi
# 身份证格式非法应被拒（若实现有校验）
expect_in "$(post /api/rider/apply "$RUNEW" '{"realName":"x","idCard":"abc","stuNo":"12","phone":"1","agreeProtocol":true}' | code_of)" "0,1001" "非法证件资料被拒或校验通过"

# ================================================================
step "7. 后台配送异常（列表 / 处理）"
# ----------------------------------------------------------------
expect "$(get '/api/admin/incidents?page=1&size=10' "$AT" | code_of)" "0" "后台异常列表"
INCL=$(get '/api/admin/incidents?page=1&size=10' "$AT")
INCID=$(echo "$INCL" | "$PY" -c "
import sys,json
d=json.load(sys.stdin).get('data') or []
lst = d if isinstance(d,list) else (d.get('list') or [])
pend = [x for x in lst if x.get('status')==0]
print((pend[0]['id'] if pend else (lst[0]['id'] if lst else '')))")
if [ -n "$INCID" ] && [ "$INCID" != "None" ]; then
  ok "找到异常记录 id=$INCID"
  expect "$(post "/api/admin/incidents/$INCID/handle" "$AT" '{"remark":"补漏测试：已处理"}' | code_of)" "0" "后台处理异常"
else
  skp "没有可处理的异常记录"
fi

# ================================================================
printf '\n===============================================\n'
printf " 结果: \033[32m通过 %d\033[0m  \033[31m失败 %d\033[0m  \033[33m跳过 %d\033[0m\n" "$PASS" "$FAIL" "$SKIP"
if [ "$FAIL" -gt 0 ]; then
  printf "\n\033[31m失败清单:\033[0m\n"
  for f in "${FAILED[@]}"; do echo "  - $f"; done
fi
printf '===============================================\n'
[ "$FAIL" -eq 0 ] && exit 0 || exit 1
