-- ============================================================
-- UGC 内容安全检测：审计日志表 + 平台开关
--
-- 背景：评价 / 售后 / 反馈 / 骑手异常上报都是用户生成内容。微信审核对含 UGC
-- 的小程序要求接入内容安全检测（msg_sec_check / media_check_async），
-- 未接入是提审被驳回的高频原因。本表同时作为审核举证材料。
-- ============================================================
SET NAMES utf8mb4;

CREATE TABLE IF NOT EXISTS `content_audit_log` (
  `id`         BIGINT       NOT NULL AUTO_INCREMENT,
  `biz`        VARCHAR(32)  NOT NULL COMMENT '业务：review/aftersale/feedback/incident',
  `user_id`    BIGINT       DEFAULT NULL COMMENT '提交者 user.id',
  `openid`     VARCHAR(64)  DEFAULT NULL COMMENT '提交者小程序 openid',
  `kind`       VARCHAR(16)  NOT NULL COMMENT 'text / media',
  `content`    VARCHAR(255) DEFAULT NULL COMMENT '文本片段或图片 URL',
  `result`     VARCHAR(16)  NOT NULL COMMENT 'pass/review/risky/error/submitted',
  `label`      VARCHAR(32)  DEFAULT NULL COMMENT '微信返回的违规标签',
  `errcode`    INT          DEFAULT NULL COMMENT '微信返回的 errcode',
  `created_at` DATETIME     NOT NULL,
  PRIMARY KEY (`id`),
  KEY `idx_cal_biz_time` (`biz`, `created_at`),
  KEY `idx_cal_result` (`result`),
  KEY `idx_cal_user` (`user_id`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci COMMENT='UGC 内容安全审计日志';

-- 平台开关：后台「配置」页可随时关闭（本地联调或误杀时用）。
-- 默认 true；但真正生效还需要配置 wechat.miniapp.appid/secret，否则服务内部直接跳过。
INSERT INTO `sys_config` (`config_key`, `config_value`, `value_type`, `group_key`, `remark`, `updated_at`)
VALUES ('feature.content_check', 'true', 'bool', 'feature',
        'UGC 内容安全检测开关（评价/售后/反馈/异常上报），关闭后不做微信 msg_sec_check 校验', NOW())
ON DUPLICATE KEY UPDATE `remark` = VALUES(`remark`);
