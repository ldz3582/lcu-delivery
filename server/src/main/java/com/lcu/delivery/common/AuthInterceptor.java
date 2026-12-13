package com.lcu.delivery.common;

import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Component;
import org.springframework.web.servlet.HandlerInterceptor;

import java.util.Set;

/**
 * 统一鉴权：解析 token -> 按路径前缀校验角色。
 * 后台再按 admin_user.role 做细粒度权限隔离（SUPER / CS / FINANCE / AUDITOR / OPERATOR）。
 */
@Component
public class AuthInterceptor implements HandlerInterceptor {

    private final JwtService jwtService;
    private final JdbcTemplate jdbc;

    /** 只读角色可以访问的后台模块（按路径关键字匹配） */
    private static final Set<String> FINANCE_KEYS = Set.of("finance", "settlement", "withdraw", "stats", "orders/export");
    private static final Set<String> AUDITOR_KEYS = Set.of("shops", "riders", "users", "announcement", "products");
    private static final Set<String> CS_KEYS = Set.of("orders", "after-sales", "incidents", "reviews", "users",
            "announcements", "feedbacks", "announcement");
    /** 所有后台角色都要能进的公共能力：登录后落地的概览页 + 自己的账号信息。
     *  用精确路径集合，避免模糊匹配把 finance/overview 之类误放行。 */
    private static final Set<String> COMMON_EXACT = Set.of("overview", "me");

    public AuthInterceptor(JwtService jwtService, JdbcTemplate jdbc) {
        this.jwtService = jwtService;
        this.jdbc = jdbc;
    }

    /** 免登录即可访问、但「有 token 时应识别用户」的路径。
     *  典型：店铺详情要标记本店券「已领」，未登录也要能看，登录了就得带 userId。 */
    private static final Set<String> OPTIONAL_AUTH_PREFIXES = Set.of("/api/shops");

    /**
     * 入驻自助接口：任何已登录用户都可调用（不要求已是商家/骑手）。
     * 否则「想入驻 → 需要商家权限 → 需要先入驻」形成死锁。
     */
    private static final Set<String> SELF_SERVICE_PATHS = Set.of(
            "/api/merchant/apply", "/api/merchant/status",
            "/api/rider/apply", "/api/rider/status");

    private static boolean isSelfService(String path) {
        String p = path;
        while (p.length() > 1 && p.endsWith("/")) {
            p = p.substring(0, p.length() - 1);
        }
        return SELF_SERVICE_PATHS.contains(p);
    }

    private boolean isOptionalAuthPath(String path) {
        for (String prefix : OPTIONAL_AUTH_PREFIXES) {
            // 精确等于 /api/shops，或以 /api/shops/ 开头（不能误伤 /api/shopsXxx）
            if (path.equals(prefix) || path.startsWith(prefix + "/")) {
                return true;
            }
        }
        return false;
    }

    @Override
    public boolean preHandle(HttpServletRequest request, HttpServletResponse response, Object handler) {
        if ("OPTIONS".equalsIgnoreCase(request.getMethod())) {
            return true;
        }
        String path = request.getRequestURI();

        // 公开但可选登录的接口：解析 token（若有）以便识别用户，但不强制登录。
        // 背景：/api/shops/** 曾放在 excludePathPatterns 里，拦截器根本不执行，
        // UserContext 恒为空 → 店铺券 claimed 永远 false → 领过的券重新进店又显示可领（已实测复现）。
        if (isOptionalAuthPath(path)) {
            String tk = bearer(request);
            if (tk != null) {
                try {
                    UserContext.set(jwtService.parse(tk));
                } catch (Exception ignore) {
                    // token 过期/非法就当游客，不挡访问
                }
            }
            return true;
        }

        String token = bearer(request);
        if (token == null) {
            throw new BizException(ErrorCode.UNAUTHORIZED, "请先登录");
        }
        AuthUser user = jwtService.parse(token);
        UserContext.set(user);
        if (path.startsWith("/api/admin/") && !user.is("ADMIN")) {
            throw new BizException(ErrorCode.FORBIDDEN, "需要管理员权限");
        }
        // 入驻申请/查询状态必须对「任何已登录用户」开放：
        // 想成为商家/骑手，前提就是先能提交申请 —— 要求「已经是商家」会形成死锁。
        // 注意 JWT 里的角色是登录时签发的，申请后需重新登录才会变成 MERCHANT/RIDER。
        if (path.startsWith("/api/merchant/") && !isSelfService(path) && !user.is("MERCHANT")) {
            throw new BizException(ErrorCode.FORBIDDEN, "需要商家权限");
        }
        if (path.startsWith("/api/rider/") && !isSelfService(path) && !user.is("RIDER")) {
            throw new BizException(ErrorCode.FORBIDDEN, "需要骑手权限");
        }
        if (path.startsWith("/api/admin/") && !path.startsWith("/api/admin/login")) {
            checkAdminPermission(user.id(), path);
        }
        return true;
    }

    /**
     * 后台细粒度权限：
     *  SUPER 全通；账号管理 / 平台配置 / 围栏只有 SUPER；
     *  FINANCE 只能财务类；AUDITOR 只能审核类；CS 只能订单/售后/评价类；OPERATOR 只读常见查询。
     */
    private void checkAdminPermission(Long adminId, String path) {
        String role;
        try {
            role = jdbc.queryForObject("SELECT role FROM admin_user WHERE id = ?", String.class, adminId);
        } catch (Exception e) {
            throw new BizException(ErrorCode.FORBIDDEN, "管理员账号不存在");
        }
        if (role == null || role.isBlank()) {
            role = "OPERATOR";
        }
        if ("SUPER".equals(role)) {
            return;
        }
        String p = path.substring("/api/admin/".length());
        if (p.startsWith("accounts") || p.startsWith("configs") || p.startsWith("fence")
                || p.startsWith("pay-config")) {
            throw new BizException(ErrorCode.FORBIDDEN, "只有超级管理员可以操作「账号 / 平台配置 / 围栏 / 支付配置」");
        }
        // 订单导出含佣金/商家收入/骑手收入等财务字段，只归财务角色和 SUPER。
        // 不能落在 CS 的 "orders" 前缀里，否则客服可导出全量经营数据（已实测复现并修复）。
        if (p.startsWith("orders/export")) {
            if (!"FINANCE".equals(role)) {
                throw new BizException(ErrorCode.FORBIDDEN, "当前角色（" + role + "）无权导出订单财务数据");
            }
            return;
        }
        // 概览页是所有角色登录后的落地页，必须放行，否则非 SUPER 一登录就 403。
        // 注意：这里必须用「精确等于」，不能用下面的 matches() 做 contains 模糊匹配，
        // 否则 common 里的 "overview" 会命中 "finance/overview"，
        // 导致客服（CS）/审核（AUDITOR）能读到平台全部财务数据（已实测复现并修复）。
        if (COMMON_EXACT.contains(p)) {
            return;
        }
        boolean allowed = switch (role) {
            case "FINANCE" -> matches(p, FINANCE_KEYS);
            case "AUDITOR" -> matches(p, AUDITOR_KEYS);
            case "CS" -> matches(p, CS_KEYS);
            case "OPERATOR" -> true;
            default -> false;
        };
        if (!allowed) {
            throw new BizException(ErrorCode.FORBIDDEN, "当前角色（" + role + "）无权访问该功能");
        }
    }

    private boolean matches(String path, Set<String> keys) {
        for (String k : keys) {
            if (path.startsWith(k) || path.contains("/" + k)) {
                return true;
            }
        }
        return false;
    }

    @Override
    public void afterCompletion(HttpServletRequest request, HttpServletResponse response, Object handler, Exception ex) {
        UserContext.clear();
    }

    private String bearer(HttpServletRequest request) {
        String header = request.getHeader("Authorization");
        if (header == null || header.isBlank()) {
            return null;
        }
        return header.startsWith("Bearer ") ? header.substring(7) : header;
    }
}
