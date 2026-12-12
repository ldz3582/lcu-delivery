package com.lcu.delivery.common;

import com.fasterxml.jackson.core.type.TypeReference;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.springframework.web.client.RestClient;

import java.util.Map;

/**
 * 微信开放接口响应的统一解析。
 *
 * <p>为什么需要：微信 {@code api.weixin.qq.com} 的很多接口（尤其是错误分支）
 * 返回的 {@code Content-Type} 是 {@code text/plain} 而不是 {@code application/json}。
 * 直接用 RestClient 的 {@code .body(Map.class)} 会抛
 * {@code UnknownContentTypeException: no suitable HttpMessageConverter ... text/plain}，
 * 把「微信明确返回了错误码」误判成「微信服务不可用」，真实登录因此失败且难以排查。
 *
 * <p>这里统一按 {@code String} 取回再用 Jackson 解析，忽略 Content-Type。
 */
public final class WxResponse {

    private static final ObjectMapper JSON = new ObjectMapper();

    private WxResponse() {
    }

    /** 执行请求并把响应体解析成 Map；空响应返回空 Map。 */
    public static Map<String, Object> parse(RestClient.RequestHeadersSpec<?> spec) {
        String body = spec.retrieve().body(String.class);
        if (body == null || body.isBlank()) {
            return Map.of();
        }
        try {
            return JSON.readValue(body, new TypeReference<Map<String, Object>>() {
            });
        } catch (Exception e) {
            throw new IllegalStateException("微信接口返回非 JSON 响应：" + abbreviate(body), e);
        }
    }

    private static String abbreviate(String s) {
        String t = s.replaceAll("\\s+", " ").trim();
        return t.length() <= 200 ? t : t.substring(0, 200) + "…";
    }
}
