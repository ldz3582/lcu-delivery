#!/usr/bin/env bash
# ============================================================
# 数据库每日备份：mysqldump → gzip → 保留 N 天
#
# 与服务器上既有的备份体系保持一致：
#   - 目录   /opt/lcu/backup        （不是 backups，老备份在这里，别换目录）
#   - 命名   lcu-YYYYmmdd-HHMM.sql.gz （保留期按这个模式清理，换名字老备份就永不回收）
#   - 内容   --databases 会带上 CREATE DATABASE / USE，恢复时不用先手动建库
#
# 用法（在服务器 /opt/lcu 下）：
#   ./backup.sh                 # 备份一次
#   ./backup.sh --verify        # 备份 + 校验（gzip 完整性、建表语句条数）
#   KEEP_DAYS=14 ./backup.sh
#
# crontab（每天 03:15，由 bootstrap-server.sh 自动安装）：
#   15 3 * * * cd /opt/lcu && ./backup.sh --verify >> ./data/backup.log 2>&1
#
# 恢复（务必先演练一次）：
#   gzip -dc backup/lcu-20261212-0330.sql.gz | \
#     docker compose exec -T mysql mysql -uroot -p"$(grep ^MYSQL_ROOT_PASSWORD= .env | cut -d= -f2)"
# ============================================================
set -euo pipefail

APP_DIR="${APP_DIR:-$(cd "$(dirname "$0")" && pwd)}"
BACKUP_DIR="${BACKUP_DIR:-$APP_DIR/backup}"
KEEP_DAYS="${KEEP_DAYS:-30}"
COMPOSE="${COMPOSE:-docker compose}"
VERIFY=0
[ "${1:-}" = "--verify" ] && VERIFY=1

cd "$APP_DIR"
if [ ! -f .env ]; then
  echo "缺少 $APP_DIR/.env，无法读取数据库账号" >&2
  exit 1
fi

env_get() { sed -n "s/^$1=//p" .env | tail -1 | tr -d '\r'; }

# 优先用 root：--databases / --routines / --triggers 需要更宽的权限
DB_USER="root"
DB_PASS="$(env_get MYSQL_ROOT_PASSWORD)"
if [ -z "$DB_PASS" ]; then
  DB_USER="$(env_get MYSQL_USER)"; DB_USER="${DB_USER:-lcu}"
  DB_PASS="$(env_get MYSQL_PASSWORD)"
fi
if [ -z "$DB_PASS" ]; then
  echo ".env 里既没有 MYSQL_ROOT_PASSWORD 也没有 MYSQL_PASSWORD" >&2
  exit 1
fi
DB_NAME="$(env_get MYSQL_DATABASE)"; DB_NAME="${DB_NAME:-lcu_delivery}"

mkdir -p "$BACKUP_DIR"
TS="$(date +%Y%m%d-%H%M)"
OUT="$BACKUP_DIR/lcu-${TS}.sql.gz"

echo "[$(date '+%F %T')] 开始备份 $DB_NAME -> $OUT"

# --single-transaction : InnoDB 一致性快照，不锁表，白天跑也不影响下单
# --no-tablespaces     : 避免需要额外的 PROCESS 权限
# --routines --triggers : 存储过程/触发器一起备（老脚本就有，别丢）
# --databases          : 带上 CREATE DATABASE，恢复时不用先建库
$COMPOSE exec -T mysql mysqldump \
  -u"$DB_USER" -p"$DB_PASS" \
  --single-transaction --quick --no-tablespaces \
  --routines --triggers --databases \
  --default-character-set=utf8mb4 \
  "$DB_NAME" | gzip -9 > "$OUT"

SIZE="$(wc -c < "$OUT" | tr -d ' ')"
if [ "$SIZE" -lt 1024 ]; then
  echo "!! 备份异常：只有 ${SIZE} 字节，保留现场并退出（容器未运行或密码不对？）" >&2
  exit 1
fi
echo "[$(date '+%F %T')] 完成：$((SIZE / 1024)) KB"

if [ "$VERIFY" = "1" ]; then
  # 备份最怕「文件在但打不开」：先验完整性，再确认里面有建表语句
  gzip -t "$OUT" || { echo "!! gzip 校验失败，备份损坏" >&2; exit 1; }
  TABLES="$(gzip -dc "$OUT" | grep -c '^CREATE TABLE' || true)"
  echo "[校验] gzip 完整；含 $TABLES 条 CREATE TABLE"
  if [ "$TABLES" -lt 1 ]; then
    echo "!! 备份里没有建表语句，疑似空库" >&2
    exit 1
  fi
fi

# 清理过期备份（沿用老命名模式 lcu-*.sql.gz，历史文件也会被正常回收）
find "$BACKUP_DIR" -maxdepth 1 -name 'lcu-*.sql.gz' -type f -mtime +"$KEEP_DAYS" -delete 2>/dev/null || true
COUNT="$(find "$BACKUP_DIR" -maxdepth 1 -name 'lcu-*.sql.gz' -type f | wc -l | tr -d ' ')"
echo "[$(date '+%F %T')] 保留 $KEEP_DAYS 天，现有 $COUNT 份备份"
