-- ============================================================
-- 2026-12-01 优惠券防重复领取：user_coupon 补唯一索引
--
-- 背景：同一用户并发领同一张券，能领到多张（实测 12 并发领到 9~11 张）。
--       根因是应用层「先查再插」(check-then-act)，必须由唯一索引在库层兜底。
--
-- 为什么需要单独迁移：
--   * schema.sql 已包含该索引，但它只对新库生效；
--   * 存量库可能已经存在重复数据，直接 ALTER TABLE ADD UNIQUE 会因
--     Duplicate entry 失败，导致升级中断。
--
-- 本脚本幂等：可重复执行。
--   1) 先按 (coupon_id,user_id) 去重，保留 id 最小（最早领取）的那条；
--   2) 再判断索引是否存在，不存在才添加。
--
-- 去重策略说明：保留最早领取的那张，其余视为历史脏数据删除。
--   若有已使用（status=1）的券被删，请先跑一次核对：
--     SELECT coupon_id,user_id,COUNT(*) c FROM user_coupon
--      GROUP BY coupon_id,user_id HAVING c>1;
-- ============================================================
SET NAMES utf8mb4;

-- 1) 去重：同券同人只保留 id 最小的那条
DELETE uc1 FROM `user_coupon` uc1
  INNER JOIN `user_coupon` uc2
    ON uc1.`coupon_id` = uc2.`coupon_id`
   AND uc1.`user_id`   = uc2.`user_id`
   AND uc1.`id`        > uc2.`id`;

-- 2) 索引不存在才添加（MySQL 不支持 ADD INDEX IF NOT EXISTS）
SET @idx_exists := (
  SELECT COUNT(*) FROM information_schema.statistics
   WHERE table_schema = DATABASE()
     AND table_name   = 'user_coupon'
     AND index_name   = 'uk_coupon_user'
);

SET @ddl := IF(@idx_exists = 0,
  'ALTER TABLE `user_coupon` ADD UNIQUE KEY `uk_coupon_user` (`coupon_id`,`user_id`)',
  'DO 0');

PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

-- 3) 自检：索引应存在，且无重复
SELECT
  (SELECT COUNT(*) FROM information_schema.statistics
    WHERE table_schema = DATABASE() AND table_name = 'user_coupon'
      AND index_name = 'uk_coupon_user')                       AS index_columns,
  (SELECT COUNT(*) FROM (
     SELECT coupon_id, user_id FROM `user_coupon`
      GROUP BY coupon_id, user_id HAVING COUNT(*) > 1) t)      AS duplicate_groups;
