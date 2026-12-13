package com.lcu.delivery.job;

import com.baomidou.mybatisplus.core.toolkit.Wrappers;
import com.lcu.delivery.modules.order.OrderStatus;
import com.lcu.delivery.modules.order.entity.Order;
import com.lcu.delivery.modules.order.mapper.OrderMapper;
import com.lcu.delivery.modules.pay.PayService;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;

import java.time.LocalDateTime;
import java.util.List;

/**
 * 支付主动对账任务（每 3 分钟）。
 *
 * <p>背景：本项目实测到微信支付的**异步回调完全没有到达**服务器
 * （nginx 访问日志里 {@code /api/pay/notify} 与 {@code /api/pay/refund-notify}
 * 接收次数为 0，前端只能靠 {@code /api/pay/sync} 主动确认）。一旦回调不可靠，
 * 只靠「用户回到小程序触发 sync」是危险的——用户付完款直接杀掉小程序，订单就会
 * 一直停在「待支付」。
 *
 * <p>本任务定期把「仍在待支付、但已经发起过预支付」的订单拿去问微信真实状态，
 * 已支付就补记，不等用户回来、也不依赖回调。与
 * {@link OrderTimeoutJob} 关单前的核对形成双保险：
 * <ul>
 *   <li>本任务：早发现、早补记（不用等 15 分钟）</li>
 *   <li>关单前核对：最后一道闸，防止把已支付订单关掉</li>
 * </ul>
 *
 * <p>设计取舍：批量任务不加 {@code @Transactional}，每单各自事务，
 * 单笔失败不影响其余（与 {@link OrderTimeoutJob} 同样的坑，见其注释）。
 */
@Component
public class PayReconcileJob {

    private static final Logger log = LoggerFactory.getLogger(PayReconcileJob.class);

    /** 只回看最近 3 小时，避免长期堆积的脏单反复打微信接口。 */
    private static final int LOOKBACK_HOURS = 3;
    private static final int BATCH = 50;

    private final OrderMapper orderMapper;
    private final PayService payService;

    public PayReconcileJob(OrderMapper orderMapper, PayService payService) {
        this.orderMapper = orderMapper;
        this.payService = payService;
    }

    @Scheduled(fixedDelay = 180_000, initialDelay = 45_000)
    public void reconcilePending() {
        List<Order> list = orderMapper.selectList(Wrappers.<Order>lambdaQuery()
                .eq(Order::getStatus, OrderStatus.UNPAID)
                .ge(Order::getCreatedAt, LocalDateTime.now().minusHours(LOOKBACK_HOURS))
                .orderByAsc(Order::getId)
                .last("limit " + BATCH));
        if (list.isEmpty()) {
            return;
        }
        int fixed = 0;
        for (Order order : list) {
            try {
                // reconcileOrder 内部会跳过「没发起过预支付」的订单，不会去问微信
                if (payService.reconcileOrder(order.getId())) {
                    fixed++;
                    log.info("对账补记：订单 {} 实际已支付", order.getOrderNo());
                }
            } catch (Exception e) {
                // 单笔失败不影响其余；下轮再试
                log.warn("对账失败 orderId={}：{}", order.getId(), e.getMessage());
            }
        }
        if (fixed > 0) {
            log.info("本轮对账完成：扫描 {} 笔待支付订单，补记 {} 笔", list.size(), fixed);
        }
    }
}
