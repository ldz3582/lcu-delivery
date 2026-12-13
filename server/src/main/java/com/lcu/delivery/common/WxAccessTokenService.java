package com.lcu.delivery.common;

import com.lcu.delivery.config.WechatProperties;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.stereotype.Component;
import org.springframework.web.client.HttpClientErrorException;
import org.springframework.web.client.RestClient;

import java.util.Map;

/**
 * 微信 access_token 的**全局唯一**缓存。
 *
 * <p>为什么必须集中管理：微信的 access_token 是「应用级唯一」——任何一次重新获取，
 * 都会让之前发出去的那个立刻失效。如果每个服务各存一份、各自去取，
 * 就会互相把对方的 token 踩掉。
 *
 * <p>本项目实测踩过：`ContentSecurityService` 与 `NotifyService` 各有一份缓存，
 * 一方取新 token 后另一方持有的是失效 token，调用内容安全接口时微信返回
 * <b>HTTP 412（空 body）</b>，被 fail-open 逻辑当成「微信不可用」直接放行，
 * 导致 UGC 内容审核实际完全没生效。
 *
 * <p>另外，token 也可能因为运营在别处调用、或微信侧被动失效而突然不可用，
 * 所以调用方在收到 401/412/40001 时应调用 {@link #invalidate()} 后重试一次。
 */
@Component
public class WxAccessTokenService {

    private static final Logger log = LoggerFactory.getLogger(WxAccessTokenService.class);
    private static final String TOKEN_URL = "https://api.weixin.qq.com/cgi-bin/token";

    private final WechatProperties wechat;
    private final RestClient restClient;

    private volatile String token;
    private volatile long expireAt;

    public WxAccessTokenService(WechatProperties wechat) {
        this.wechat = wechat;
        this.restClient = RestClient.builder().build();
    }

    /** 小程序 AppID；未配置返回 null。 */
    public String appid() {
        return wechat == null || wechat.miniapp() == null || blank(wechat.miniapp().appid())
                ? null : wechat.miniapp().appid().trim();
    }

    public String secret() {
        return wechat == null || wechat.miniapp() == null || blank(wechat.miniapp().secret())
                ? null : wechat.miniapp().secret().trim();
    }

    /** 是否已配置小程序凭证（未配置时各调用方直接跳过，不影响本地开发）。 */
    public boolean configured() {
        return appid() != null && secret() != null;
    }

    /** 丢弃当前缓存，下次调用重新获取。收到 401/412/40001 时应调用。 */
    public void invalidate() {
        token = null;
        expireAt = 0;
    }

    /**
     * 取 access_token（带缓存，提前 5 分钟过期）。
     *
     * @throws IllegalStateException 未配置凭证或微信返回错误
     */
    public String token() {
        long now = System.currentTimeMillis();
        String t = token;
        if (t != null && now < expireAt) {
            return t;
        }
        synchronized (this) {
            if (token != null && System.currentTimeMillis() < expireAt) {
                return token;
            }
            String appid = appid();
            String secret = secret();
            if (appid == null || secret == null) {
                throw new IllegalStateException("未配置小程序 AppID/AppSecret");
            }
            String url = TOKEN_URL + "?grant_type=client_credential&appid=" + appid + "&secret=" + secret;
            Map<String, Object> resp = WxResponse.parse(restClient.get().uri(url));
            Object v = resp.get("access_token");
            if (v == null) {
                throw new IllegalStateException("获取 access_token 失败：" + resp);
            }
            int expiresIn = resp.get("expires_in") instanceof Number n ? n.intValue() : 7200;
            token = String.valueOf(v);
            expireAt = System.currentTimeMillis() + Math.max(60, expiresIn - 300) * 1000L;
            log.info("微信 access_token 已刷新，有效期 {}s", expiresIn);
            return token;
        }
    }

    /**
     * 判断异常是否属于「token 失效」类，需要刷新后重试。
     * 微信对失效 token 的返回并不统一：可能是 HTTP 401/412 空响应，也可能是 40001。
     */
    public static boolean isTokenExpired(Throwable e) {
        if (e instanceof HttpClientErrorException h) {
            int sc = h.getStatusCode().value();
            return sc == 401 || sc == 412 || sc == 400;
        }
        String m = e.getMessage();
        if (m == null) {
            return false;
        }
        return m.contains("40001") || m.contains("40014") || m.contains("42001")
                || m.contains("access_token is invalid");
    }

    private static boolean blank(String s) {
        return s == null || s.isBlank();
    }
}
