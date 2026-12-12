# 部署到阿里云 ECS（单机 Docker）

目标机器：阿里云 ECS `2 vCPU / 2 GiB`，Alibaba Cloud Linux 3.2104 LTS 64 位，公网 IP 见下。
一台机器跑完：MySQL 8.4 + Redis 7.4 + Spring Boot 后端 + Nginx（管理后台静态站 + `/api` 反代）。

```
ECS (47.102.49.46)
└── Docker
    ├── lcu-mysql   3306（仅容器网络）
    ├── lcu-redis   6379（仅容器网络）
    ├── lcu-api     8080（仅容器网络）
    └── lcu-web     80 → / 管理后台、/api 后端、/uploads 图片、/health
```

## 一条命令部署

```bash
cd lcu-delivery
SERVER=root@47.102.49.46 ./deploy/deploy.sh
```

脚本做的事（可重复执行）：

1. 本机构建后端 jar（`server/target/delivery-0.1.0.jar`）+ 管理后台 `dist`
2. 组装 `deploy/.stage/`：jar、dist、compose、nginx、SQL 初始化脚本
3. `rsync` 到服务器 `/opt/lcu`（不覆盖 `data/`、`uploads/`、`.env`）
4. 服务器基线：**2G swap**、Docker + compose 插件、registry 镜像加速、目录
5. 首次生成 `.env`（随机数据库/Redis 密码、随机 JWT/加密密钥）
6. `docker build` 出镜像 + `docker compose up -d`，然后 `http://<IP>/health` 轮询直到 UP

只想换 jar 复用构建：`SERVER=root@47.102.49.46 ./deploy/deploy.sh --reuse-jar`

## ⚠️ 部署前必做：安全组放通 80

部署成功 ≠ 能打开。阿里云默认安全组只有 22/3389/ICMP，**80 必须手动加**：

实例页 → 网络与安全组 → 安全组 → 配置规则 → 入方向 → 快速添加规则 →
勾选 **Web HTTP 流量访问**（和 **Web HTTPS 流量访问**）→ 确定。

判定方法（花 1 秒）：

```bash
nc -vz 47.102.49.46 80     # 通 = 好了
```

> 2026-11-06 实测：安全组未放通时，**服务器自己 curl 自己的公网 IP 也超时**，
> 但 `ss -ltnp | grep :80` 能看到 docker-proxy 在监听——这个组合就是安全组问题，
> 不要去改 Nginx 或 iptables。

## 部署后

| 地址 | 说明 |
| --- | --- |
| `http://47.102.49.46/` | 管理后台，`admin` / `<部署时生成的强密码，见服务器 /opt/lcu/.env>`（多角色：`kefu`/`caiwu`/`shenhe` 同密码） |
| `http://47.102.49.46/api/shops` | 后端接口自检 |
| `http://47.102.49.46/health` | 健康检查（反代 `/actuator/health`） |

实测速度（从外网）：`/` 86ms，`/api/shops` 450ms，`/api/categories` 166ms。
外网跑完整 `ops/smoke-test.sh` 27 步全通过。

调试命令（在服务器 `/opt/lcu`）：

```bash
docker compose ps
docker compose logs -f --tail=100 api
docker compose restart api
docker compose down            # 停（数据在 ./data，不丢）
```

## 关键约定（踩过的坑）

- **SQL 顺序**：`schema.sql → migration-*.sql → seed.sql → demo.sql`。
  实测 demo.sql 写在迁移之前会因 `banner` 表不存在直接中断，后端随后因缺 `notice` 列 500。
- **初始化只在空库执行**：`init/` 挂到 `/docker-entrypoint-initdb.d`，MySQL 数据目录非空时被忽略。
  要重灌数据：`docker compose down && rm -rf data/mysql && docker compose up -d`。
- **admin 初始密码**：`admin_user` 为空时后端会创建 `admin`，默认随机密码只打在日志里。
  部署包通过 `.env` 的 `ADMIN_INIT_PASSWORD` 固定成 `<部署时生成的强密码，见服务器 /opt/lcu/.env>`，演示才可登录。
- **2G 内存**：JVM `-Xmx480m`、MySQL buffer pool 128M、Redis maxmemory 96M，并强制 2G swap。
- **图片**：存在容器卷 `./uploads`，对外走 `/uploads/**`，`APP_PUBLIC_BASE_URL` 留空即按请求 Host 拼。

## 运维三件套：备份 / 巡检 / 限流

2C2G 单机没有这三样就是「赌运气」——对应的正是上线检查清单里
「每日备份在跑且有恢复演练」「监控告警能收到」两条。
`deploy.sh` 会自动上传这两个脚本，`bootstrap-server.sh` 自动装进 crontab，**不用手工配**。

### 每日备份（自动 03:15）

`backup.sh` 用 `mysqldump --single-transaction` 做一致性快照，**不锁表**，白天手工跑也不影响下单。

```bash
./backup.sh --verify      # 手工跑一次并自校验
crontab -l | grep lcu-managed     # 确认定时任务已装
```

- 产物：`backup/lcu-<YYYYmmdd-HHMM>.sql.gz`，默认保留 30 天（`KEEP_DAYS=14 ./backup.sh` 可改）
- 命名和目录与服务器上既有的备份体系一致，**历史备份会继续被保留策略回收**，不会变成孤儿
- `--verify` 会 `gzip -t` 验完整性 + 数 `CREATE TABLE` 条数，防「文件在但打不开」
- 备份带 `--databases --routines --triggers`，恢复时不用先手动建库
- `deploy.sh` 的 rsync 已排除 `backup/**`，**重新部署不会把备份删掉**

恢复（务必提前演练一次，别等出事才第一次试）：

```bash
# 备份用 --databases 生成，自带 CREATE DATABASE / USE，直接灌回去即可
gzip -dc backup/lcu-20261212-0330.sql.gz | docker compose exec -T mysql \
  mysql -uroot -p"$(grep ^MYSQL_ROOT_PASSWORD= .env | cut -d= -f2)"
```

### 每 5 分钟巡检（自动）

`monitor.sh` 查四件事：容器是否都 `running`、`/health` 是否 200、
根分区使用率（默认 ≥85% 告警）、可用内存（默认 <120MB 告警）。

```bash
./monitor.sh        # 退出码 0=正常，1=异常，异常会列出具体项
```

要收推送就配企业微信机器人（不配只写日志）：

```bash
WECOM_WEBHOOK='https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=xxx' ./monitor.sh
```

### Nginx 限流（已内置）

`nginx/default.conf` 里已经配好：

| 范围 | 限制 | 超出 |
| --- | --- | --- |
| `/api/**` | 每 IP **10 r/s**，突发 20 | 429 |
| `/api/auth/login`、`/api/admin/login` | 每 IP **1 r/s**，突发 5 | 429 |

500 日活实测峰值 30~50 QPS，分散到各 IP 后 10 r/s 很宽松；真被刷就调 `rate=`。
改完必须重载（`nginx -t` 先验语法，不然配错了会把整站拦掉）：

```bash
docker compose exec web nginx -t && docker compose exec web nginx -s reload
```

## 上 HTTPS（小程序正式上线的硬门槛）

微信小程序**不允许请求 IP，也不允许 http**，必须是「已备案域名 + HTTPS」。
备案只是行政许可 —— 备案通过 ≠ 域名可用，还要自己配 A 记录和证书。

### 先自检现在的状态

```bash
dig +short api.mybujizhan.cn      # 必须回显服务器公网 IP；空 = 没配 A 记录
nc -vz api.mybujizhan.cn 443      # 通 = 证书已生效；不通 = 还没上 HTTPS
```

### 路线一：Let's Encrypt 自动签发（推荐，不用控制台操作）

前提：A 记录已生效、服务器 80 端口公网可达。全程在服务器 `/opt/lcu` 下执行。

```bash
# 1) 装 certbot
dnf install -y certbot

# 2) 签发（webroot 复用已挂载的 admin 目录，nginx 的 location / 能直接返回校验文件）
certbot certonly --webroot -w /opt/lcu/admin -d api.mybujizhan.cn \
  --non-interactive --agree-tos --register-unsafely-without-email

# 3) 拷到 nginx 读的位置
cp -fL /etc/letsencrypt/live/api.mybujizhan.cn/fullchain.pem /opt/lcu/certs/fullchain.pem
cp -fL /etc/letsencrypt/live/api.mybujizhan.cn/privkey.pem  /opt/lcu/certs/privkey.pem
chmod 644 /opt/lcu/certs/fullchain.pem && chmod 600 /opt/lcu/certs/privkey.pem

# 4) 启用 443
cd /opt/lcu/nginx && cp https.conf.example https.conf
cd /opt/lcu && docker compose exec web nginx -t && docker compose exec web nginx -s reload
curl -I https://api.mybujizhan.cn/health
```

**⚠️ 必须显式启动续期定时器**（实测踩坑）：
`certbot` 包只把 `certbot-renew.timer` 设成 `enabled`，**没有真的启动**，
`systemctl is-active` 显示 `inactive (dead)`、`list-timers` 显示 0 个定时器，
证书 90 天后会静默过期。务必执行并确认：

```bash
systemctl enable --now certbot-renew.timer
systemctl list-timers certbot-renew.timer     # 必须能看到 NEXT 时间
```

**续期后要同步给 nginx**：nginx 读的是 `/opt/lcu/certs` 的副本，所以要有 deploy hook：

```bash
cat > /etc/letsencrypt/renewal-hooks/deploy/lcu-nginx.sh <<'EOS'
#!/usr/bin/env bash
set -u
cp -fL /etc/letsencrypt/live/api.mybujizhan.cn/fullchain.pem /opt/lcu/certs/fullchain.pem
cp -fL /etc/letsencrypt/live/api.mybujizhan.cn/privkey.pem  /opt/lcu/certs/privkey.pem
chmod 644 /opt/lcu/certs/fullchain.pem && chmod 600 /opt/lcu/certs/privkey.pem
cd /opt/lcu && docker compose exec -T web nginx -s reload
EOS
chmod +x /etc/letsencrypt/renewal-hooks/deploy/lcu-nginx.sh
certbot renew --dry-run      # 演练，必须全绿
```

> ACME 校验文件落在 `admin/.well-known/acme-challenge/`，`deploy.sh` 的 rsync
> 已排除 `admin/.well-known/**`，否则一次 rsync 部署就会删掉它、导致续期失败。

### 路线二：阿里云免费 DV 证书

控制台「数字证书管理服务」→ 免费证书 → 绑定域名 → 下载 Nginx 格式，
把 `fullchain.pem` / `privkey.pem` 放进 `/opt/lcu/certs/`，然后执行路线一的第 4 步。
注意免费证书有效期 3 个月且**不会自动续期**，到期要重新申请上传替换。

### 前置：DNS A 记录

两条路线都要求先把 `api` 记录指向服务器公网 IP：

```bash
# 云解析 DNS → 新增记录 → A → 主机记录 api → 记录值 <服务器公网IP>
dig +short api.mybujizhan.cn      # 必须回显服务器 IP，否则证书签不下来
```

> `deploy.sh` 已排除 `certs/**` 和 `nginx/https.conf`，重新部署**不会**删掉证书或关掉 443。
> 443 端口和 `./certs` 挂载在 compose 里已预先声明，启用时不需要再改 compose。

### 之后才能填微信后台

「开发管理 → 开发设置 → 服务器域名」里 `request` / `uploadFile` / `downloadFile`
都填 `https://api.mybujizhan.cn`。**这一项每月只能改 5 次** ——
先用 `curl` 确认域名已能访问，再填。

## 小程序端（不在这台服务器上）

小程序代码不能「部署」到 ECS，只能上传到微信平台：

1. `apps/lcu-mobile/.env.production` 填 `VITE_API_BASE=https://<已备案域名>`（微信要求 HTTPS + 备案 + 后台「服务器域名」白名单）
2. 微信开发者工具导入 `apps/lcu-mobile`，或用 `ops/publish-wechat.sh build|upload`
3. 目前只有公网 IP，`http://47.102.49.46` 只能给 **H5 预览 / 管理后台** 用；
   真机小程序需要先备案域名 + HTTPS，部署包已留好 Nginx 443 扩展位（加证书即可）

## 回滚

```bash
ssh root@47.102.49.46 'cd /opt/lcu && ls -lh delivery.jar && docker compose restart api'
```

旧 jar 建议在服务器上留一份：`cp delivery.jar delivery.jar.bak.$(date +%F-%H%M)`。
