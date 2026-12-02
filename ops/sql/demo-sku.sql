-- ============================================================
-- 补充演示数据：规格 SKU
-- 背景：ops/sql/demo.sql 里全部商品 has_sku = 0，product_sku 表为空，
--       导致冒烟测试第 22 步「规格 SKU 算价」只能跳过，
--       带规格的商品链路（选规格算价 / 不选规格被拒）从未被验证过。
-- 做法：给店铺 1 的「黄焖鸡米饭（小份）」配 2 个规格，并把 has_sku 置 1。
-- 幂等：先按 product_id 清理再插入，可重复执行。
-- ============================================================
SET NAMES utf8mb4;

-- 1) 给商品 1 配置规格
DELETE FROM `product_sku` WHERE `product_id` = 1;

INSERT INTO `product_sku` (`product_id`,`name`,`price`,`stock`,`status`) VALUES
  (1, '小份·微辣', 1500, 100, 1),
  (1, '大份·加饭', 1800, 100, 1),
  (1, '双拼·加蛋', 2200, 50,  1);

UPDATE `product` SET `has_sku` = 1 WHERE `id` = 1;

-- 2) 再给「黄焖排骨饭」配一个规格，覆盖第二个商品
DELETE FROM `product_sku` WHERE `product_id` = 3;

INSERT INTO `product_sku` (`product_id`,`name`,`price`,`stock`,`status`) VALUES
  (3, '标准份', 2000, 80, 1),
  (3, '大份',   2400, 40, 1);

UPDATE `product` SET `has_sku` = 1 WHERE `id` = 3;
