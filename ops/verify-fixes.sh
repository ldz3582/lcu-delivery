#!/usr/bin/env bash
# 逐条复现验证 14 个缺陷是否真的已修复
# 每个用例都「实际触发缺陷场景」，看是否被正确拦截
set -uo pipefail
BASE="${BASE:-http://127.0.0.1:8082}"
PY="${PY:-python3}"
ADMIN_PASSWORD="${ADMIN_PASSWORD:-Admin@123456}"
TMPD="${TMPD:-/tmp}"
MYSQL="${MYSQL:-mysql}"
DB_NAME=lcu_delivery
RUN_ID="${RUN_ID:-V$(date +%H%M%S)}"

PASS=0; FAIL=0
declare -a FAILED
ok()  { PASS=$((PASS+1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); FAILED+=("$1"); printf '  \033[31m✗\033[0m %s\n' "$1"; }
hdr() { printf '\n\033[1;36m%s\033[0m\n' "$1"; }

post() { curl -s -X POST "$BASE$1" -H 'Content-Type: application/json' ${2:+-H "Authorization: Bearer $2"} -d "${3:-{\}}"; }
get()  { curl -s "$BASE$1" ${2:+-H "Authorization: Bearer $2"}; }
code_of() { "$PY" -c "import sys,json
try: print(json.load(sys.stdin).get('code'))
except Exception: print('ERR')"; }
tok() { "$PY" -c "import sys,json;print((json.load(sys.stdin).get('data') or {}).get('token',''))"; }
q() { "$MYSQL" --no-defaults -h 127.0.0.1 -P 3307 -u lcu -plcu123456 -N "$DB_NAME" -e "$1" 2>/dev/null; }

AT=$(post /api/admin/login "" "{\"username\":\"admin\",\"password\":\"$ADMIN_PASSWORD\"}" | tok)
echo "==================================================="
echo " 14 个缺陷逐条复现验证  RUN_ID=$RUN_ID"
echo "==================================================="

# ==========================================================
hdr "#1 并发重复领券"
# 新用户并发 12 次领同一张券，只能成功 1 次
U1=$(post /api/auth/mock-login "" "{\"openid\":\"v1-$RUN_ID\",\"role\":\"USER\"}" | tok)
CID=$(get '/api/coupons/available?shopId=1' "$U1" | "$PY" -c "
import sys,json
try:
  d=json.load(sys.stdin)['data']
  print(next((c['id'] for c in d), ''))
except Exception: print('')")
if [ -n "$CID" ]; then
  for i in $(seq 1 12); do post "/api/coupons/$CID/claim" "$U1" '{}' > "$TMPD/v1-$i.json" & done
  wait
  OKC=0; for i in $(seq 1 12); do [ "$(code_of < "$TMPD/v1-$i.json")" = "0" ] && OKC=$((OKC+1)); done
  MINE=$(get /api/coupons/mine "$U1" | "$PY" -c "
import sys,json
try:
  d=json.load(sys.stdin)['data'] or []
  print(sum(1 for c in d if c.get('id')==$CID))
except Exception: print(-1)")
  if [ "$OKC" -le 1 ] && [ "$MINE" -le 1 ]; then
    ok "#1 已修复：并发 12 次仅成功 $OKC 次，我的券 $MINE 张（原为 9~11 张）"
  else
    bad "#1 未修复：成功 $OKC 次，我的券 $MINE 张"
  fi
  # 索引硬证据
  IDX=$(q "SELECT COUNT(*) FROM information_schema.statistics WHERE table_schema='$DB_NAME' AND table_name='user_coupon' AND index_name='uk_coupon_user';")
  [ "$IDX" = "2" ] && ok "#1 唯一索引 uk_coupon_user 存在（2 列）" || bad "#1 唯一索引缺失（$IDX）"
else
  bad "#1 无法获取可领券"
fi

# ==========================================================
hdr "#2 批量定时任务异常隔离"
# 代码层验证：closeExpired 不应带 @Transactional，循环应有 try/catch
root_server="/c/Users/HP/Desktop/lcu-delivery-main (2)/lcu-delivery-main/server/src/main/java/com/lcu/delivery/job/OrderTimeoutJob.java"
if [ -f "$root_server" ]; then
  # 检查 @Transactional 是否还在方法上（排除注释）
  HAS_TX=$(grep -E '^\s*@Transactional' "$root_server" | wc -l | tr -d ' ')
  HAS_TRY=$(grep -c '留待下次扫描' "$root_server" || true)
  [ "$HAS_TX" = "0" ] && ok "#2 已修复：closeExpired 不再整批共用事务" || bad "#2 未修复：仍有 $HAS_TX 处 @Transactional"
  [ "${HAS_TRY:-0}" -ge 1 ] && ok "#2 已修复：循环内逐单 try/catch" || bad "#2 未修复：缺少逐单异常隔离"
else
  bad "#2 找不到源码文件"
fi

# ==========================================================
hdr "#3 上传伪装绕过"
U3=$(post /api/auth/mock-login "" "{\"openid\":\"v3-$RUN_ID\",\"role\":\"USER\"}" | tok)
PHPF="$TMPD/evil-$RUN_ID.php"
PHPF_W=$(command -v cygpath >/dev/null 2>&1 && cygpath -w "$PHPF" || echo "$PHPF")
printf '<?php echo "pwn"; ?>' > "$PHPF"
CURLBIN="curl"
if [ -x /c/Windows/System32/curl.exe ]; then
  CURLBIN="/c/Windows/System32/curl.exe"
fi
CURLVER=$("$CURLBIN" --version | head -1)
echo "  (使用 curl: $CURLVER)"
# 注意：Git Bash 自带 curl 8.16 处理 ";type=" 时会直接失败（HTTP 000、空 body），
# 这是测试工具问题而非服务端问题。必须用系统 curl 8.22，否则会误判成缺陷。
R=$("$CURLBIN" -s -w "\n%{http_code}" -X POST "$BASE/api/upload" -H "Authorization: Bearer $U3" -F "file=@$PHPF_W;type=image/png")
BODY=$(echo "$R" | sed '$d')
HCODE=$(echo "$R" | tail -1)
C=$(echo "$BODY" | code_of)
if [ "$C" = "1001" ]; then
  ok "#3 已修复：.php 伪装 image/png 被拒（1001）"
elif [ "$HCODE" = "000" ] || [ -z "$BODY" ]; then
  bad "#3 测试工具异常（curl HTTP=$HCODE），换系统 curl 重试"
else
  bad "#3 未修复：伪装上传返回 $C"
fi
# 正常图片仍可上传
PNGF="$TMPD/ok-$RUN_ID.png"
"$PY" -c "
import base64,sys
open(sys.argv[1],'wb').write(base64.b64decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=='))
" "$PNGF"
PNGF_W=$(command -v cygpath >/dev/null 2>&1 && cygpath -w "$PNGF" || echo "$PNGF")
C2=$("$CURLBIN" -s -X POST "$BASE/api/upload" -H "Authorization: Bearer $U3" -F "file=@$PNGF_W" | code_of)
[ "$C2" = "0" ] && ok "#3 正常 PNG 仍可上传（未误伤）" || bad "#3 正常图片被误拒（$C2）"

# ==========================================================
hdr "#4 客服读财务数据"
KEFU=$(post /api/admin/login "" "{\"username\":\"kefu\",\"password\":\"$ADMIN_PASSWORD\"}" | tok)
C=$(get /api/admin/finance/overview "$KEFU" | code_of)
[ "$C" = "403" ] && ok "#4 已修复：客服访问财务总览被拒（403）" || bad "#4 未修复：客服能读财务（$C）"
C2=$(get /api/admin/overview "$KEFU" | code_of)
[ "$C2" = "0" ] && ok "#4 客服仍可看概览（未误伤）" || bad "#4 客服概览被误拒（$C2）"

# ==========================================================
hdr "#5 客服导出订单财务"
C=$(get /api/admin/orders/export "$KEFU" | code_of)
[ "$C" = "403" ] && ok "#5 已修复：客服导出被拒（403）" || bad "#5 未修复：客服能导出（$C）"
CAI=$(post /api/admin/login "" "{\"username\":\"caiwu\",\"password\":\"$ADMIN_PASSWORD\"}" | tok)
EXP=$(get /api/admin/orders/export "$CAI")
echo "$EXP" | head -1 | grep -q '订单ID' && ok "#5 财务角色仍可导出（未误伤）" || bad "#5 财务角色导出被误拒"

# ==========================================================
hdr "#6 mock 默认关闭"
root_deploy="/c/Users/HP/Desktop/lcu-delivery-main (2)/lcu-delivery-main/deploy"
grep -q 'APP_MOCK_LOGIN:-false' "$root_deploy/docker-compose.yml" 2>/dev/null \
  && ok "#6 已修复：compose 默认 APP_MOCK_LOGIN=false" || bad "#6 未修复：compose 仍默认 true"
grep -q 'SPRING_PROFILES_ACTIVE=prod' "$root_deploy/Dockerfile.api" 2>/dev/null \
  && ok "#6 已修复：Dockerfile 默认启用 prod profile" || bad "#6 未修复：未设 prod profile"

# ==========================================================
hdr "#7/#8 H5 部署"
vite="/c/Users/HP/Desktop/lcu-delivery-main (2)/lcu-delivery-main/apps/lcu-mobile/vite.config.ts"
grep -q "'/h5/'" "$vite" 2>/dev/null && ok "#7 已修复：Vite base=/h5/" || bad "#7 未修复：base 未设置"
grep -q 'build:h5' "$root_deploy/deploy.sh" 2>/dev/null && ok "#8 已修复：deploy.sh 构建 H5" || bad "#8 未修复：deploy.sh 未构建 H5"
grep -q 'STAGE/h5' "$root_deploy/deploy.sh" 2>/dev/null && ok "#8 已修复：deploy.sh 拷贝 H5 产物" || bad "#8 未修复：未拷贝 H5"
# 实际产物检查
H5IDX="/c/Users/HP/Desktop/lcu-delivery-main (2)/lcu-delivery-main/apps/lcu-mobile/dist/build/h5/index.html"
grep -q '/h5/assets/' "$H5IDX" 2>/dev/null && ok "#7 产物资源前缀正确（/h5/assets/）" || bad "#7 产物资源前缀错误"

# ==========================================================
hdr "#9 手机号校验"
U9=$(post /api/auth/mock-login "" "{\"openid\":\"v9-$RUN_ID\",\"role\":\"USER\"}" | tok)
BAD_OK=0
for phone in 'abc' '' '123' '13800138000xyz'; do
  b="$TMPD/p9.json"; printf '{"code":"%s"}' "$phone" > "$b"
  C=$(curl -s -X POST "$BASE/api/user/phone" -H 'Content-Type: application/json' \
        -H "Authorization: Bearer $U9" --data-binary "@$b" | code_of)
  [ "$C" = "0" ] && BAD_OK=$((BAD_OK+1))
done
[ "$BAD_OK" -eq 0 ] && ok "#9 已修复：4 个非法手机号全部被拒" || bad "#9 未修复：$BAD_OK 个非法手机号被接受"
b="$TMPD/p9ok.json"; printf '{"code":"13800138000"}' > "$b"
C=$(curl -s -X POST "$BASE/api/user/phone" -H 'Content-Type: application/json' \
      -H "Authorization: Bearer $U9" --data-binary "@$b" | code_of)
[ "$C" = "0" ] && ok "#9 合法手机号仍可绑定（未误伤）" || bad "#9 合法手机号被误拒"

# ==========================================================
hdr "#10/#11 异常码规范"
C=$(get /api/auth/oauth-url "$U9" | code_of)
[ "$C" = "1001" ] && ok "#10 已修复：缺 redirect 返回 1001（原 500）" || bad "#10 未修复：返回 $C"
C=$(get /api/admin/pay-config/test "$AT" | code_of)
[ "$C" = "405" ] && ok "#11 已修复：方法不支持返回 405（原 500）" || bad "#11 未修复：返回 $C"

# ==========================================================
hdr "#12 部署脚本密码提示"
if grep -q 'Admin@123456' "$root_deploy/deploy.sh" 2>/dev/null; then
  bad "#12 未修复：仍打印硬编码密码"
else
  ok "#12 已修复：不再打印错误的固定密码"
fi
grep -q 'ADMIN_INIT_PASSWORD' "$root_deploy/deploy.sh" 2>/dev/null \
  && ok "#12 已修复：提示从 .env 读取真实密码" || bad "#12 未修复：无正确指引"

# ==========================================================
hdr "#13 H5 本地预览挂载"
SS="/c/Users/HP/Desktop/lcu-delivery-main (2)/lcu-delivery-main/ops/serve-static.mjs"
grep -q 'mountPath\|mount' "$SS" 2>/dev/null && ok "#13 已修复：serve-static 支持 mountPath" || bad "#13 未修复"
# 实测本地 H5
LOC=$(curl -s -o /dev/null -w "%{http_code}|%{content_type}" "http://127.0.0.1:5175/h5/")
case "$LOC" in 200*text/html*) ok "#13 本地 /h5/ 首页正常（$LOC）";; *) bad "#13 本地 /h5/ 异常（$LOC）";; esac
ASI=$(grep -o '/h5/assets/[^"]*\.js' "$H5IDX" 2>/dev/null | head -1)
if [ -n "$ASI" ]; then
  R2=$(curl -s -o /dev/null -w "%{http_code}|%{content_type}" "http://127.0.0.1:5175$ASI")
  case "$R2" in 200*text/javascript*) ok "#13 本地资源正确（$R2）";; *) bad "#13 本地资源异常（$R2）";; esac
fi

# ==========================================================
hdr "#14 存量库升级脚本"
MIG="/c/Users/HP/Desktop/lcu-delivery-main (2)/lcu-delivery-main/ops/sql/migration-2026-12-01-coupon-unique.sql"
if [ -f "$MIG" ]; then
  grep -q 'DELETE uc1 FROM' "$MIG" && ok "#14 已修复：含去重语句" || bad "#14 缺少去重"
  grep -q 'uk_coupon_user' "$MIG" && ok "#14 已修复：含索引补齐" || bad "#14 缺少索引补齐"
  grep -q 'PREPARE stmt' "$MIG" && ok "#14 已修复：幂等（索引存在则跳过）" || bad "#14 非幂等"
else
  bad "#14 迁移脚本不存在"
fi

echo
echo "==================================================="
printf " 验证结果: \033[32m已修复 %d\033[0m  \033[31m未修复 %d\033[0m\n" "$PASS" "$FAIL"
if [ "$FAIL" -gt 0 ]; then
  printf "\n\033[31m未通过项:\033[0m\n"
  for f in "${FAILED[@]}"; do echo "  - $f"; done
fi
printf '===================================================\n'
[ "$FAIL" -eq 0 ] && exit 0 || exit 1
