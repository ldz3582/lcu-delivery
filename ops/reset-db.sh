#!/usr/bin/env bash
# ============================================================
# 数据库重置：从零重建 lcu_delivery，供「干净环境」回归验证
#
# 为什么需要：反复跑测试会累积订单/结算/提现/拒单次数等状态，
# 隐藏「依赖历史数据才能通过」的问题。上线前应从空库跑一遍。
#
# 用法：
#   MYSQL=/d/develop/waimai-env/mysql/bin/mysql.exe ./reset-db.sh
# 环境变量：
#   DB_HOST(127.0.0.1) DB_PORT(3307) DB_NAME(lcu_delivery)
#   DB_USER(lcu) DB_PASS(lcu123456)
# ============================================================
set -euo pipefail

MYSQL="${MYSQL:-mysql}"
DB_HOST="${DB_HOST:-127.0.0.1}"
DB_PORT="${DB_PORT:-3307}"
DB_NAME="${DB_NAME:-lcu_delivery}"
DB_USER="${DB_USER:-lcu}"
DB_PASS="${DB_PASS:-lcu123456}"

HERE="$(cd "$(dirname "$0")" && pwd)"
SQL_DIR="$HERE/sql"

mysql_run() { # $1=database(可空) $2=file
  local db="$1" file="$2"
  if [ -n "$db" ]; then
    "$MYSQL" --no-defaults -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" -p"$DB_PASS" \
      --default-character-set=utf8mb4 "$db" < "$file"
  else
    "$MYSQL" --no-defaults -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" -p"$DB_PASS" \
      --default-character-set=utf8mb4 < "$file"
  fi
}

echo "==> 1) 删除并重建数据库 $DB_NAME"
"$MYSQL" --no-defaults -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" -p"$DB_PASS" \
  --default-character-set=utf8mb4 -e "
    DROP DATABASE IF EXISTS \`$DB_NAME\`;
    CREATE DATABASE \`$DB_NAME\` DEFAULT CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;
  "

echo "==> 2) 建表 schema.sql"
mysql_run "$DB_NAME" "$SQL_DIR/schema.sql"

echo "==> 3) 基础种子 seed.sql"
mysql_run "$DB_NAME" "$SQL_DIR/seed.sql"

echo "==> 4) 迁移 migration-*.sql（按文件名排序；demo.sql 依赖 feat5 建的 banner 表）"
for f in $(ls "$SQL_DIR"/migration-*.sql 2>/dev/null | sort); do
  echo "    - $(basename "$f")"
  mysql_run "$DB_NAME" "$f" 2>/dev/null || echo "      (跳过：可能已包含在 schema 中)"
done

echo "==> 5) 演示数据 demo.sql"
mysql_run "$DB_NAME" "$SQL_DIR/demo.sql"

echo "==> 6) 规格演示数据 demo-sku.sql（供 SKU 用例）"
[ -f "$SQL_DIR/demo-sku.sql" ] && mysql_run "$DB_NAME" "$SQL_DIR/demo-sku.sql"

echo "==> 7) 校验"
"$MYSQL" --no-defaults -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" -p"$DB_PASS" \
  --default-character-set=utf8mb4 "$DB_NAME" -e "
    SELECT 'shops' t, COUNT(*) n FROM shop
    UNION ALL SELECT 'products', COUNT(*) FROM product
    UNION ALL SELECT 'skus', COUNT(*) FROM product_sku
    UNION ALL SELECT 'users', COUNT(*) FROM user
    UNION ALL SELECT 'coupons', COUNT(*) FROM coupon
    UNION ALL SELECT 'configs', COUNT(*) FROM sys_config
    UNION ALL SELECT 'admin_user', COUNT(*) FROM admin_user;
  "
echo "==> 完成：数据库已重置为初始状态"
echo ""
echo "!! 重要：admin_user 等初始化数据由后端启动时写入，重置后必须重启后端："
echo "     dev.cmd restart      （或 ops\\\\dev-windows.ps1 start）"
echo "   否则管理员账号为空，所有后台接口会返回 401。"
