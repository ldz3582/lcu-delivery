# 聊大外卖 · 缺陷修复清单

> 本文档记录本次测试期间发现并修复的全部缺陷，供上线前复核与后续维护参考。
>
> 验证规模：177 个后端接口 / 三端前端 / 3 个定时任务
> 回归方式：四套件连续三轮零失败（详见文末「验证记录」）

---

## 一、缺陷总览

| # | 缺陷 | 等级 | 类型 | 影响 |
| --- | --- | --- | --- | --- |
| 1 | 同一用户可并发重复领券 | **严重** | 资金安全 | 可脚本刷券，直接资金损失 |
| 2 | 批量定时任务异常不隔离 | **严重** | 可用性 | 一条坏单导致整批订单卡死 |
| 3 | 上传文件可伪装绕过白名单 | **高** | 安全 | 可上传 .php 等可执行文件 |
| 4 | 客服/审核可读取平台财务数据 | **高** | 越权 | 经营数据泄露 |
| 5 | 客服可导出全量订单财务数据 | **高** | 越权 | 佣金/商家收入/骑手收入泄露 |
| 6 | mock 模式默认开启 | **高** | 配置安全 | 可伪造身份、不付款下单 |
| 7 | H5 子路径部署后白屏 | **中** | 部署 | 线上 H5 完全不可用 |
| 8 | 部署脚本漏构建/拷贝 H5 | **中** | 部署 | /h5/ 为空目录 |
| 9 | 手机号绑定无任何校验 | **中** | 数据质量 | 任意字符串入库 |
| 10 | 缺必填参数返回 500 | **低** | 健壮性 | 错误信息误导 |
| 11 | 请求方法不支持返回 500 | **低** | 健壮性 | 错误信息误导 |
| 12 | 部署脚本打印错误的管理员密码 | **低** | 运维体验 | 运维登录失败 |
| 13 | H5 本地预览白屏（改 base 引入） | **低** | 开发体验 | 本地调不动 |
| 14 | 存量库加唯一索引会失败 | **中** | 升级 | 升级中断 |
| 15 | 店铺券领取后重新进店又显示可领 | **高** | 功能缺陷 | 用户可感知，误以为没领到，重复点击报错 |

**统计：严重 2 / 高 5 / 中 4 / 低 4，共 15 个**

---

## 二、严重缺陷

### #1 同一用户可并发重复领券

**位置**：`server/src/main/java/com/lcu/delivery/modules/coupon/CouponService.java#L164`

**现象**：同一用户并发 12 次领同一张券，实际领到 **9~11 张**。

**根因**：典型的 check-then-act（TOCTOU）竞态

```java
Long got = selectCount(userId, couponId);   // 先查
if (got > 0) throw new BizException("这张券你已经领过了");
...
userCouponMapper.insert(uc);                // 再插
```

库存扣减用了条件更新（正确），但「每人限领一张」只是先查再插，并发下多个请求能同时通过检查。且 `user_coupon` 表**没有唯一索引兜底**。

**修复**（双层）：

1. **数据库层**：`schema.sql` 增加唯一索引
   ```sql
   UNIQUE KEY `uk_coupon_user` (`coupon_id`,`user_id`)
   ```
2. **代码层**：捕获 `DuplicateKeyException`，回补已扣库存，返回「已领过」而非 500

**验证**：修复后并发 12 次 → 成功 1 次、我的券 1 张（连测 3 次全 PASS）

**存量库升级**：见 [`ops/sql/migration-2026-12-01-coupon-unique.sql`](ops/sql/migration-2026-12-01-coupon-unique.sql)

---

### #2 批量定时任务异常不隔离

**位置**：`server/src/main/java/com/lcu/delivery/job/OrderTimeoutJob.java#L49`

**现象**：`closeUnpaid()` 批量关单时，**任意一单抛异常会导致整批回滚**，同批次其他订单也关不掉，且后续扫描无法自愈。

实测数据（修复前）：

```
订单 90 status=0   订单 91 status=0   订单 92 status=0
订单 93 status=0   订单 94 status=0   订单 95 status=0
```

6 条订单（仅 2 条是坏单）全部永久停留在「待支付」。

**根因**：两层问题叠加

1. `closeExpired()` 带 `@Transactional`，整批共用一个事务
2. `closeUnpaid()` 循环内**没有 try/catch**

**关键点**：仅加 try/catch **无效**。`@Transactional` 下发生 SQL 约束冲突后，事务已被标记 `rollback-only`，即便 catch 住，提交时仍会整批撤销。

**修复**：

1. 移除 `closeExpired()` 的 `@Transactional`，让每单走自己的事务
2. 循环内加逐单 `try/catch`，失败记录 warn 留待下轮

**验证**（用 CHECK 约束强制某单失败）：

```
修复后：
[正常] 102 status=60  ✓
[坏单] 103 status=0   ← 被约束卡住，不影响其他单
[正常] 104 status=60  ✓
移除约束后：103 被下一轮自动补关 → status=60  ✓
```

---

## 三、高危缺陷

### #3 上传文件可伪装绕过白名单

**位置**：`server/src/main/java/com/lcu/delivery/modules/upload/UploadController.java#L75`

**现象**：`.php` 文件声明 `Content-Type: image/png` 后上传成功，落盘为 `.png` 但内容是可执行 PHP。

**根因**：原逻辑「文件名后缀合法就用文件名，否则**回退信任客户端声明的 Content-Type**」。

**修复**：改为**读取文件头魔数**判定真实类型，不信任任何客户端声明。

```java
// JPEG: FF D8 FF
// PNG:  89 50 4E 47 0D 0A 1A 0A
// GIF:  GIF8
// WEBP: RIFF....WEBP
```

同时改用 `getBytes()` + `Files.write()`，避免 `getInputStream()` 后再 `transferTo` 导致空响应。

**验证**：
- `.php` 伪装 `image/png` → `1001 只支持 jpg/png/webp/gif 图片`
- 真 PNG 内容 + `.php` 后缀 → 规范化为 `.png` 正常落盘
- 正常图片不受影响

---

### #4 客服/审核可读取平台财务数据

**位置**：`server/src/main/java/com/lcu/delivery/common/AuthInterceptor.java#L86`

**现象**：`kefu`（客服）访问 `/api/admin/finance/overview` 返回 `code:0`，拿到 GMV、平台佣金、骑手支出、提现额等 15 个财务字段。

**根因**：公共白名单用 `matches()` 做 `contains` 模糊匹配，`"overview"` 命中了 `"finance/overview"`。

**修复**：公共权限改为**精确路径匹配**

```java
private static final Set<String> COMMON_EXACT = Set.of("overview", "me");
if (COMMON_EXACT.contains(p)) return;
```

**验证后的权限矩阵**：

| 角色 | overview | finance | export | shops |
| --- | --- | --- | --- | --- |
| admin (SUPER) | ✓ | ✓ | ✓ | ✓ |
| caiwu (FINANCE) | ✓ | ✓ | ✓ | 403 |
| shenhe (AUDITOR) | ✓ | 403 | 403 | ✓ |
| kefu (CS) | ✓ | 403 | 403 | 403 |

---

### #5 客服可导出全量订单财务数据

**位置**：`server/src/main/java/com/lcu/delivery/common/AuthInterceptor.java#L89`

**现象**：`/api/admin/orders/export` 命中 CS 角色的 `"orders"` 前缀，客服能下载含**平台佣金、商家收入、骑手收入**的 CSV。

**修复**：单独收紧为仅 `FINANCE` 和 `SUPER`

```java
if (p.startsWith("orders/export")) {
    if (!"FINANCE".equals(role)) {
        throw new BizException(FORBIDDEN, "当前角色（" + role + "）无权导出订单财务数据");
    }
    return;
}
```

---

### #6 mock 模式默认开启

**位置**：`deploy/docker-compose.yml`、`deploy/Dockerfile.api`

**现象**：compose 写的是 `APP_MOCK_LOGIN: ${APP_MOCK_LOGIN:-true}`，**默认值 true**，且 Dockerfile 未启用 prod profile。`.env` 漏配就会以 mock 模式上线。

**实测 mock 模式的攻击面（6 条全部成功）**：

```
1) 任意 openid 登录 USER      : 成功
2) mock_merchant 登录商家     : 成功（可接管店铺）
3) mock_rider 登录骑手        : 成功
4) mock-accounts 泄露商家账号 : 暴露 16 个店 openid
5) 任意学号直接注册登录       : 成功
6) 无支付凭据直接标记已支付   : 成功（可白嫖订单）
```

**修复**：

1. compose 默认值改为 `false`
2. Dockerfile 加 `SPRING_PROFILES_ACTIVE=prod`（`application-prod.yml` 强制 mock 关闭）

**验证**（prod profile 下）：

```
✓ mock-login 已被禁用
✓ mock_merchant / mock_rider 无法登录
✓ mock-accounts 返回 0 条
✓ 学号登录返回 403
✓ 伪造 wx code 被拒
```

### #15 店铺券领取后重新进店又显示可领

**位置**：`server/src/main/java/com/lcu/delivery/common/WebConfig.java#L44`、`AuthInterceptor.java#L36`

**现象**：在店铺页领取本店优惠券后，退出店铺再重新进入，优惠券又变回「可领取」状态。

**根因**：`/api/shops/**` 被放在拦截器的 `excludePathPatterns` 白名单里，**拦截器根本不执行**。
而店铺详情接口需要「有 token 时识别用户」来标记本店券的 `claimed`：

```java
// ShopController.detail
AuthUser u = UserContext.get();
return Result.ok(shopService.detail(id, u == null ? null : u.id()));
```

白名单导致 `UserContext` 恒为 null → `userId` 传 null → `shopCoupons()` 里 `claimed` 全部为 `false`
→ 前端重新拉详情时拿到「未领取」，又显示成可领。

**实测复现**（修复前）：

```
1) 进店：券 3 状态 = unclaimed
2) 领取结果 code=0
3) 重新进入店铺：券 3 状态 = unclaimed   ← BUG
```

**修复**：把 `/api/shops/**` 移出白名单，改由拦截器内「可选鉴权」处理——
有 token 就解析并设置上下文（token 非法则当游客，不阻断访问），无 token 照常公开访问。

**验证**：

```
1) 进店：券 3 状态 = unclaimed
2) 领取结果 code=0
3) 重新进入店铺：券 3 状态 = claimed   ✓
4) 未登录访问店铺: 6 张券, claimed=true 的有 0   ✓（游客仍能看）
5) 领券中心：已从可领列表移除   ✓
```

连续 3 轮全部通过。回归四套件 283 项 × 2 轮零失败。

**回归脚本**：`ops/verify-coupon-claimed.sh`

---

## 四、中低危缺陷

### #7 H5 子路径部署后白屏

**位置**：`apps/lcu-mobile/vite.config.ts`、`deploy/nginx/default.conf`

**现象**：Nginx 把 H5 挂在 `/h5/`，但产物资源是绝对路径 `/assets/xxx.js`，浏览器去主站根目录取 → 全部 404 → 白屏。

**修复**：Vite 生产构建 `base=/h5/`，资源变为 `/h5/assets/...`；Nginx 的 `/h5/` 段修正 `alias` + `try_files`。

**验证**：`/h5/` 首页 200，三个资源全部 200 且 content-type 正确。

---

### #8 部署脚本漏构建/拷贝 H5

**位置**：`deploy/deploy.sh#L49`

**现象**：`mkdir -p .../h5` 建了目录，但**从未构建或拷贝 H5 产物**，只拷了 admin 的 dist → 线上 `/h5/` 是空目录。

**修复**：新增 `2b/6 构建 H5` 步骤并拷入 `h5/`。

---

### #9 手机号绑定无任何校验

**位置**：`server/src/main/java/com/lcu/delivery/modules/user/UserService.java#L32`

**现象**：`"abc"`、`""`、`"13800138000xyz"` 全部返回 `code:0`。因为存的是掩码，前端看不出错。

**修复**：加正则校验

```java
if (!p.matches("^1[3-9]\\d{9}$")) {
    throw new BizException(PARAM, "请输入正确的 11 位手机号");
}
```

---

### #10 / #11 缺参数、方法不支持返回 500

**位置**：`server/src/main/java/com/lcu/delivery/common/GlobalExceptionHandler.java`

**现象**：`GET /api/auth/oauth-url` 不带 `redirect` 返回 `{"code":500,"msg":"服务开小差了"}`；用 GET 调 POST 接口同样 500。

**根因**：全局异常处理器未捕获 `MissingServletRequestParameterException` 和 `HttpRequestMethodNotSupportedException`。

**修复**：补两个 handler，返回 `1001 缺少参数：xxx` 和 `405 请求方法不支持`。

---

### #12 部署脚本打印错误的管理员密码

**位置**：`deploy/deploy.sh#L116`

**现象**：结尾打印 `admin / Admin@123456`，但 `gen-env.sh` 实际生成的是**随机密码**。运维会拿错密码反复登录失败。

**修复**：改为指引从 `.env` 读取 `ADMIN_INIT_PASSWORD`。

---

### #13 H5 本地预览白屏（改 base 引入的回归）

**位置**：`ops/serve-static.mjs`、`ops/dev-windows.ps1`

**现象**：Vite base 改成 `/h5/` 后，本地 `serve-static` 挂在根路径，`/h5/assets/*` 被 `try_files` 回落成 `index.html` —— **HTTP 200 但 content-type 是 text/html**，极具迷惑性。

**修复**：`serve-static.mjs` 支持第 5 个参数 `mountPath`，dev 脚本传 `/h5/`；无前缀请求直接 404 而非回落。

---

### #14 存量库加唯一索引会失败

**位置**：`ops/sql/migration-2026-12-01-coupon-unique.sql`

**现象**：`schema.sql` 的索引只对新库生效。线上库若已有重复领券数据，直接 `ALTER TABLE ADD UNIQUE` 会因 `Duplicate entry` **升级中断**。

**修复**：幂等迁移脚本，先按 `(coupon_id,user_id)` 去重（保留 id 最小的），再用 `information_schema` 判断索引是否存在，不存在才 `ADD UNIQUE`。

**验证**（模拟坏库：删索引 + 造 3 条重复）：

```
执行后：index_columns=2  duplicate_groups=0
保留最早记录 id 50、53，重复已清理
重复执行仍 exit=0（幂等）
```

---

## 五、测试中发现但**判定为误报**的问题

以下现象在测试中出现过，经查证**不是产品缺陷**，记录以免后续重复排查：

| 现象 | 真实原因 |
| --- | --- |
| 钱包余额为 0 | T+1 冻结期未到，`SettleJob` 到期才入账，属正确行为 |
| 结算单金额少于订单金额 | 售后仲裁退款后 `reversePartial` 正确冲减 |
| `total_orders` 异常大 | demo 数据预置 + 送达递增，逻辑正确 |
| 管理员错误密码返回 401 而非 1002 | 401 才是正确语义 |
| 商品库存 -1 | 哨兵值，表示不限库存（`stock = -1`） |
| 并发下单 `OK=0` 看似通过 | 菜品单价低于起送价被 `2004` 拦截，没测到库存 |
| `/api/fence/` 返回 404 | 尾部多写斜杠，正确路径是 `/api/fence` |
| 支付自检 500 | 那是 POST 接口，测试用了 GET |
| 配送异常/取消 404 | 商家累计拒单达 3 次自动停业，后续下单 2003 |
| 上传伪装用例 PARSE_ERR | Git Bash 自带 curl 8.16 处理 `;type=` 有缺陷，系统 curl 8.22 正常 |

---

## 六、遗留待办（非代码缺陷，上线前需人工处理）

| # | 事项 | 说明 |
| --- | --- | --- |
| 1 | `.env` 填 mock 开关 | `APP_MOCK_LOGIN=false`、`APP_MOCK_PAY=false`（默认已 false，建议显式） |
| 2 | 填微信凭证 | `WX_USER_APPID` / `WX_USER_SECRET` |
| 3 | 填支付参数 | `WXPAY_MCH_ID` / `SERIAL_NO` / `API_V3_KEY` / `PRIVATE_KEY_PATH` / `NOTIFY_URL` |
| 4 | 配订阅消息模板 | `wx.template.order_status` / `wx.template.coupon` |
| 5 | 按需开身份核验 | `feature.identity_check=true` |
| 6 | 存量库补索引 | 执行 `migration-2026-12-01-coupon-unique.sql` |
| 7 | 清测试数据 | 跑 `ops/reset-db.sh` 后再启动 |

> `JWT_SECRET` / `APP_CRYPTO_KEY` / `ADMIN_INIT_PASSWORD` 由 `gen-env.sh` 自动生成随机值，无需手工处理。

---

## 七、验证记录

### 测试套件

| 脚本 | 覆盖 | 断言数 |
| --- | --- | --- |
| `ops/full-sweep-test.sh` | 全功能回归 | 200 |
| `ops/api-gap-test.sh` | 此前遗漏的 14 个接口 | 32 |
| `ops/security-test.sh` | 越权/鉴权绕过/注入/并发幂等 | 47 |
| `ops/concurrency-test.sh` | 资金并发（支付/提现/结算/退款） | 4 |
| `ops/job-scheduler-test.sh` | 定时任务实测 | 6 |
| `ops/verify-coupon-claimed.sh` | 店铺券领取状态持久化 | 5 |
| **合计** | | **294** |

### 前端验证

| 层 | 项目 | 结果 |
| --- | --- | --- |
| 管理后台 | 19 个路由 | 19 / 0 失败 |
| H5 三端 | 15 个页面 | 15 / 0 失败 |
| 小程序 | 产物完整性（29 页 × 4 类文件） | 45 / 0 失败 |

### 连续回归结果

全新数据库，四套件连跑三轮：

```
ROUND 900  sweep 200/0  gap 32/0  sec 47/0  conc 4/0
ROUND 901  sweep 200/0  gap 32/0  sec 47/0  conc 4/0
ROUND 902  sweep 200/0  gap 32/0  sec 47/0  conc 4/0
```

定时任务实测（同一轮）：

```
J1 未支付超时   第 39s 自动关单，库存 83→85
J2 接单超时     第 53s 自动退款 + 建售后工单
J3 T+N 结算     第 35s 自动入钱包 3161→5874
```

全部通过。

---

## 八、上线检查清单

```
□ .env 已填全部生产参数（微信 AppID/Secret、微信支付六项、消息模板 ID）
□ APP_MOCK_LOGIN=false 且 APP_MOCK_PAY=false
□ JWT_SECRET / APP_CRYPTO_KEY 为随机值（非代码内默认值）
□ ADMIN_INIT_PASSWORD 已记录到安全位置
□ 存量库已执行 migration-2026-12-01-coupon-unique.sql
□ 测试数据已清理（ops/reset-db.sh）
□ Nginx 已配 /api、/uploads、/h5/ 三段代理
□ 微信后台已配置「服务器域名」白名单（HTTPS + 已备案）
□ 已跑通一次真实下单 → 支付 → 接单 → 配送 → 结算全链路
```
