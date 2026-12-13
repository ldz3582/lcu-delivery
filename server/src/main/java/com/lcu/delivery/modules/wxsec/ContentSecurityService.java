package com.lcu.delivery.modules.wxsec;

import com.lcu.delivery.common.BizException;
import com.lcu.delivery.common.ErrorCode;
import com.lcu.delivery.common.WxAccessTokenService;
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

    private final SysConfigService config;
    private final JdbcTemplate jdbc;
    /** access_token 走全局共享缓存，避免与 NotifyService 互相踩掉（见 WxAccessTokenService 注释） */
    private final com.lcu.delivery.common.WxAccessTokenService tokens;

    private final RestClient restClient = RestClient.builder()
            .requestFactory(jdkFactory())
            .requestInterceptor(new WxLoggingInterceptor())
            .build();

    /**
     * 排查用：把真正发出去的请求与收到的响应打到日志里。
     * 微信对某些报文会直接回 412 空响应，只看异常看不出差别，必须看到原始报文。
     */
    static class WxLoggingInterceptor implements org.springframework.http.client.ClientHttpRequestInterceptor {
        @Override
        public org.springframework.http.client.ClientHttpResponse intercept(
                org.springframework.http.HttpRequest request, byte[] body,
                org.springframework.http.client.ClientHttpRequestExecution execution) throws java.io.IOException {
            String masked = request.getURI().toString().replaceAll("access_token=[^&]+", "access_token=***");
            log.info("[wx-req] {} {}", request.getMethod(), masked);
            log.info("[wx-req] headers={}", request.getHeaders().toSingleValueMap());
            log.info("[wx-req] body={}", new String(body, java.nio.charset.StandardCharsets.UTF_8));
            try {
                org.springframework.http.client.ClientHttpResponse resp = execution.execute(request, body);
                log.info("[wx-resp] status={}", resp.getStatusCode());
                return resp;
            } catch (org.springframework.web.client.HttpClientErrorException e) {
                log.warn("[wx-resp] 错误状态={} body={}", e.getStatusCode(), e.getResponseBodyAsString());
                throw e;
            }
        }
    }

    /** 图片检测要求公网可访问的 URL；没配公网前缀时只做文本检测。 */
    @Value("${app.public-base-url:}")
    private String publicBaseUrl;

    public ContentSecurityService(SysConfigService config, JdbcTemplate jdbc,
                                  com.lcu.delivery.common.WxAccessTokenService tokens) {
        this.config = config;
        this.jdbc = jdbc;
        this.tokens = tokens;
    }

    private static SimpleClientHttpRequestFactory timeoutFactory() {
        SimpleClientHttpRequestFactory f = new SimpleClientHttpRequestFactory();
        // 微信侧抖动不能拖慢下单/评价主链路
        f.setConnectTimeout(2000);
        f.setReadTimeout(3000);
        return f;
    }

    /**
     * 实际使用的请求工厂：改用 JDK 内置 java.net.http.HttpClient。
     *
     * <p>为什么换掉 {@link SimpleClientHttpRequestFactory}：本项目实测
     * {@code HttpURLConnection} 发出的 msg_sec_check 请求会被微信以
     * <b>HTTP 412 空响应</b>拒绝，而同样的 URL / token / body / UA
     * 用 curl 从宿主机和容器内发都是 200（IPv4、HTTP/1.1、HTTP/2 都试过）。
     * 换成 JDK HttpClient 后报文由另一套实现生成，可绕开这个差异。
     */
    private static org.springframework.http.client.JdkClientHttpRequestFactory jdkFactory() {
        java.net.http.HttpClient client = java.net.http.HttpClient.newBuilder()
                .connectTimeout(java.time.Duration.ofSeconds(2))
                .version(java.net.http.HttpClient.Version.HTTP_1_1)
                .build();
        org.springframework.http.client.JdkClientHttpRequestFactory f =
                new org.springframework.http.client.JdkClientHttpRequestFactory(client);
        f.setReadTimeout(java.time.Duration.ofSeconds(3));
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
        if (!tokens.configured()) {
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
        if (!tokens.configured()) {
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
        try {
            return postOnce(url, body);
        } catch (Exception e) {
            // token 可能被其他消费者刷掉（微信 access_token 应用级唯一），
            // 表现可能是 HTTP 401/412 空响应或 errcode 40001。
            // 这里刷新 token 重试一次，避免内容审核因 token 失效而静默放行。
            if (WxAccessTokenService.isTokenExpired(e)) {
                log.warn("内容安全接口疑似 token 失效，刷新后重试：{}", e.toString());
                tokens.invalidate();
                return postOnce(url, body);
            }
            throw e;
        }
    }

    private Map<String, Object> postOnce(String url, Map<String, Object> body) {
        String token = tokens.token();
        // 微信接口错误分支常返回 text/plain，统一走 WxResponse 解析
        return WxResponse.parse(restClient.post()
                .uri(url + "?access_token=" + token)
                .contentType(MediaType.APPLICATION_JSON)
                .body(body));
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
