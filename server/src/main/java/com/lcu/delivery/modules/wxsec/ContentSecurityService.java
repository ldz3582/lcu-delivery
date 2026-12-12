package com.lcu.delivery.modules.wxsec;

import com.lcu.delivery.common.BizException;
import com.lcu.delivery.common.ErrorCode;
import com.lcu.delivery.common.WxResponse;
import com.lcu.delivery.config.WechatProperties;
import com.lcu.delivery.modules.admin.SysConfigService;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.MediaType;
import org.springframework.http.client.SimpleClientHttpRequestFactory;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.web.client.RestClient;

import java.time.LocalDateTime;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * 微信内容安全检测（UGC 合规）。
 *
 * <p>为什么要有：评价、售后、反馈、骑手异常上报都是用户生成内容（UGC）。
 * 微信审核对含 UGC 的小程序要求接入内容安全检测，未接入是被驳回的高频原因。
 *
 * <p>两条通道：
 * <ul>
 *   <li>文本 —— {@code /wxa/msg_sec_check} v2，同步返回 pass / review / risky，命中即拦截；</li>
 *   <li>图片 —— {@code /wxa/media_check_async} v2，异步提交，结果由微信回调推送
 *       （需在公众平台「开发管理 → 消息推送」配好 URL，否则只会提交、拿不到结果）。</li>
 * </ul>
 *
 * <p>降级策略（重要，避免把线上用户卡死）：
 * <ul>
 *   <li>没配小程序 AppID/AppSecret，或后台开关 {@code feature.content_check=false}
 *       → 整体跳过，本地开发与 mock 环境不受影响；</li>
 *   <li>微信接口超时 / 报错 / 返回不认识的结构 → <b>放行</b>（fail-open），只记日志与审计表；</li>
 *   <li>只有明确判定 risky / review 或 errcode=87014 → <b>拦截</b>（fail-closed）。</li>
 * </ul>
 *
 * <p>每次判定都写入 {@code content_audit_log}：既是提审时的举证材料，也方便事后追溯。
 */
@Service
public class ContentSecurityService {

    private static final Logger log = LoggerFactory.getLogger(ContentSecurityService.class);

    private static final String TOKEN_URL = "https://api.weixin.qq.com/cgi-bin/token";
    private static final String MSG_SEC_CHECK_URL = "https://api.weixin.qq.com/wxa/msg_sec_check";
    private static final String MEDIA_CHECK_URL = "https://api.weixin.qq.com/wxa/media_check_async";

    /** 内容安全场景值：1 资料 / 2 评论 / 3 论坛 / 4 社交日志。评价、售后、反馈都按「评论」处理。 */
    private static final int SCENE_COMMENT = 2;
    /** 媒体类型：1 音频 / 2 图片。 */
    private static final int MEDIA_TYPE_IMAGE = 2;
    /** 命中违规时微信返回的业务错误码。 */
    private static final int ERRCODE_RISKY = 87014;

    private final WechatProperties wechat;
    private final SysConfigService config;
    private final JdbcTemplate jdbc;

    private final RestClient restClient = RestClient.builder()
            .requestFactory(timeoutFactory())
            .build();

    /** 图片检测要求公网可访问的 URL；没配公网前缀时只做文本检测。 */
    @Value("${app.public-base-url:}")
    private String publicBaseUrl;

    private volatile String cachedToken;
    private volatile long tokenExpireAt;

    public ContentSecurityService(WechatProperties wechat, SysConfigService config, JdbcTemplate jdbc) {
        this.wechat = wechat;
        this.config = config;
        this.jdbc = jdbc;
    }

    private static SimpleClientHttpRequestFactory timeoutFactory() {
        SimpleClientHttpRequestFactory f = new SimpleClientHttpRequestFactory();
        // 微信侧抖动不能拖慢下单/评价主链路
        f.setConnectTimeout(2000);
        f.setReadTimeout(3000);
        return f;
    }

    // ------------------------------------------------------------------ 对外入口

    /**
     * 文本检测。命中违规抛出 {@link BizException}（code=1002），否则静默返回。
     *
     * @param biz     业务标识，写进审计表，如 review / aftersale / feedback / incident
     * @param userId  提交者
     * @param openid  提交者小程序 openid（msg_sec_check v2 建议必传）
     * @param content 待检测文本，空/null 直接放行
     */
    public void checkText(String biz, Long userId, String openid, String content) {
        if (content == null || content.isBlank()) {
            return;
        }
        String appid = appid();
        String secret = secret();
        if (appid == null || secret == null) {
            return; // 未配置微信凭证：本地/内网环境不检测
        }
        if (!config.getBool("feature.content_check", true)) {
            return; // 后台开关关闭
        }

        Map<String, Object> body = new LinkedHashMap<>();
        body.put("content", content.trim());
        body.put("version", 2);
        body.put("scene", SCENE_COMMENT);
        if (openid != null && !openid.isBlank()) {
            body.put("openid", openid);
        }

        Map<String, Object> resp;
        try {
            resp = post(MSG_SEC_CHECK_URL, body);
        } catch (Exception e) {
            // fail-open：微信不可用时放行，只留证据
            log.warn("msg_sec_check 调用失败（放行）：biz={}, user={}, err={}", biz, userId, e.toString());
            audit(biz, userId, openid, "text", content, "error", null, null);
            return;
        }

        int errcode = intOf(resp.get("errcode"), 0);
        String label = null;
        String suggest = null;
        Object resultObj = resp.get("result");
        if (resultObj instanceof Map<?, ?> result) {
            suggest = strOf(result.get("suggest"));
            label = strOf(result.get("label"));
        }

        boolean risky = errcode == ERRCODE_RISKY || "risky".equals(suggest);
        boolean review = "review".equals(suggest);

        if (risky || review) {
            audit(biz, userId, openid, "text", content, risky ? "risky" : "review", label, errcode);
            log.info("内容安全拦截：biz={}, user={}, suggest={}, label={}", biz, userId, suggest, label);
            throw new BizException(ErrorCode.CONTENT_RISKY,
                    risky ? "内容含有违规信息，请修改后再提交" : "内容未通过安全校验，请调整措辞后重试");
        }

        if (errcode != 0) {
            log.warn("msg_sec_check 返回异常码（放行）：errcode={}, errmsg={}", errcode, resp.get("errmsg"));
            audit(biz, userId, openid, "text", content, "error", label, errcode);
            return;
        }

        audit(biz, userId, openid, "text", content, suggest == null ? "pass" : suggest, label, errcode);
    }

    /**
     * 图片异步检测。仅提交，结果由微信回调推送；失败不影响主流程。
     * 没配 {@code app.public-base-url} 时（图片是相对路径，微信抓不到）直接跳过。
     */
    public void submitImages(String biz, Long userId, String openid, List<String> images) {
        if (images == null || images.isEmpty()) {
            return;
        }
        String appid = appid();
        String secret = secret();
        if (appid == null || secret == null) {
            return;
        }
        if (!config.getBool("feature.content_check", true)) {
            return;
        }
        if (publicBaseUrl == null || publicBaseUrl.isBlank()) {
            log.debug("未配置 app.public-base-url，跳过图片内容安全检测：biz={}", biz);
            return;
        }

        String base = publicBaseUrl.endsWith("/")
                ? publicBaseUrl.substring(0, publicBaseUrl.length() - 1)
                : publicBaseUrl;

        for (String img : images) {
            if (img == null || img.isBlank()) {
                continue;
            }
            String url = img.startsWith("http://") || img.startsWith("https://") ? img : base + "/" + trimLeading(img);
            Map<String, Object> body = new LinkedHashMap<>();
            body.put("media_url", url);
            body.put("media_type", MEDIA_TYPE_IMAGE);
            body.put("version", 2);
            body.put("scene", SCENE_COMMENT);
            if (openid != null && !openid.isBlank()) {
                body.put("openid", openid);
            }
            try {
                Map<String, Object> resp = post(MEDIA_CHECK_URL, body);
                int errcode = intOf(resp.get("errcode"), -1);
                if (errcode != 0) {
                    log.warn("media_check_async 返回异常：biz={}, url={}, errcode={}, errmsg={}",
                            biz, url, errcode, resp.get("errmsg"));
                    audit(biz, userId, openid, "media", url, "error", null, errcode);
                } else {
                    audit(biz, userId, openid, "media", url, "submitted", null, 0);
                }
            } catch (Exception e) {
                log.warn("media_check_async 调用失败（放行）：biz={}, url={}, err={}", biz, url, e.toString());
                audit(biz, userId, openid, "media", url, "error", null, null);
            }
        }
    }

    /** 便捷重载：自动按 userId 查小程序 openid，调用方不用自己拼。 */
    public void checkText(String biz, Long userId, String content) {
        checkText(biz, userId, openidOf(userId), content);
    }

    /** 便捷重载：自动按 userId 查小程序 openid。 */
    public void submitImages(String biz, Long userId, List<String> images) {
        submitImages(biz, userId, openidOf(userId), images);
    }

    /** 查用户的 openid；查不到返回 null（msg_sec_check 的 openid 为建议项，缺了也能判）。 */
    public String openidOf(Long userId) {
        if (userId == null) {
            return null;
        }
        try {
            return jdbc.queryForObject("SELECT openid FROM `user` WHERE id = ?", String.class, userId);
        } catch (Exception e) {
            return null;
        }
    }

    // ------------------------------------------------------------------ 内部

    private Map<String, Object> post(String url, Map<String, Object> body) {
        String token = accessToken();
        // 微信接口错误分支常返回 text/plain，统一走 WxResponse 解析
        return WxResponse.parse(restClient.post()
                .uri(url + "?access_token=" + token)
                .contentType(MediaType.APPLICATION_JSON)
                .body(body));
    }

    /** access_token 有效 7200 秒，提前 5 分钟过期，避免边界失败。 */
    private String accessToken() {
        long now = System.currentTimeMillis();
        String token = cachedToken;
        if (token != null && now < tokenExpireAt) {
            return token;
        }
        synchronized (this) {
            if (cachedToken != null && System.currentTimeMillis() < tokenExpireAt) {
                return cachedToken;
            }
            String url = TOKEN_URL + "?grant_type=client_credential&appid=" + appid() + "&secret=" + secret();
            Map<String, Object> resp = WxResponse.parse(restClient.get().uri(url));
            Object t = resp == null ? null : resp.get("access_token");
            if (t == null) {
                throw new IllegalStateException("获取 access_token 失败：" + resp);
            }
            int expiresIn = intOf(resp.get("expires_in"), 7200);
            cachedToken = String.valueOf(t);
            tokenExpireAt = System.currentTimeMillis() + Math.max(60, expiresIn - 300) * 1000L;
            return cachedToken;
        }
    }

    /** 审计留痕。写库失败不能影响业务，因此整体 catch。 */
    private void audit(String biz, Long userId, String openid, String kind,
                       String content, String result, String label, Integer errcode) {
        try {
            String snippet = content == null ? null
                    : content.length() > 200 ? content.substring(0, 200) : content;
            jdbc.update("INSERT INTO content_audit_log "
                            + "(biz, user_id, openid, kind, content, result, label, errcode, created_at) "
                            + "VALUES (?,?,?,?,?,?,?,?,?)",
                    biz, userId, openid, kind, snippet, result, label, errcode, LocalDateTime.now());
        } catch (Exception e) {
            log.warn("写 content_audit_log 失败：{}", e.toString());
        }
    }

    private String appid() {
        return wechat == null || wechat.miniapp() == null || blank(wechat.miniapp().appid())
                ? null : wechat.miniapp().appid().trim();
    }

    private String secret() {
        return wechat == null || wechat.miniapp() == null || blank(wechat.miniapp().secret())
                ? null : wechat.miniapp().secret().trim();
    }

    private static boolean blank(String s) {
        return s == null || s.isBlank();
    }

    private static String trimLeading(String s) {
        int i = 0;
        while (i < s.length() && s.charAt(i) == '/') {
            i++;
        }
        return s.substring(i);
    }

    private static int intOf(Object o, int def) {
        return o instanceof Number n ? n.intValue() : def;
    }

    private static String strOf(Object o) {
        return o == null ? null : String.valueOf(o);
    }
}
