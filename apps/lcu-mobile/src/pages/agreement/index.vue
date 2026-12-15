<template>
  <view class="page">
    <view class="tabs">
      <view :class="['tab', tab === 1 ? 'on' : '']" @click="tab = 1">用户协议</view>
      <view :class="['tab', tab === 2 ? 'on' : '']" @click="tab = 2">隐私政策</view>
    </view>

    <view v-if="tab === 1" class="card">
      <view class="title">聊大外卖用户服务协议</view>
      <view class="p">一、服务说明</view>
      <view class="p">
        聊大外卖面向聊城大学在校师生提供校内餐饮与生活用品的点餐、配送服务。
        下单前请确认收货地址位于平台开放配送范围内（东校区、西校区）。
      </view>
      <view class="p">二、账号与身份</view>
      <view class="p">
        你使用微信授权登录后，平台仅获取用于识别账号的标识，不会获取你的手机号、
        通讯录或头像昵称。若平台开启校内身份核验，你需要提交学号/工号用于确认在校身份；
        未核验的账号无法下单，但不影响浏览。
      </view>
      <view class="p">三、下单与支付</view>
      <view class="p">
        订单提交后请在 15 分钟内完成支付，超时订单将自动取消。
        支付通过微信支付完成，退款按原支付渠道返回。
        已完成订单如需退款，可在订单详情发起售后，由商家或平台处理。
      </view>
      <view class="p">四、配送与售后</view>
      <view class="p">
        商家接单后由校园骑手配送。如遇少餐、错餐、超时等问题，
        可在订单详情申请售后，平台将在 1 个工作日内响应。
      </view>
      <view class="p">五、内容规范</view>
      <view class="p">
        评价、反馈等内容会经过安全检测，请勿发布违法违规信息。
        违规内容将被拦截，情节严重的账号会被限制使用。
      </view>
      <view class="p">六、联系我们</view>
      <view class="p">客服电话：18865278086（服务时间 9:00-21:00）</view>
    </view>

    <view v-else class="card">
      <view class="title">聊大外卖隐私政策</view>
      <view class="p">一、我们收集哪些信息</view>
      <view class="p">
        1. 位置信息：用于推荐附近店铺、校验收货地址是否在配送范围内、计算配送距离与运费。
      </view>
      <view class="p">
        2. 相册/摄像头：用于上传入驻资质、售后与反馈举证图片、菜品图片及订单评价图片。
      </view>
      <view class="p">
        3. 剪切板：用于填写收货地址时识别并粘贴剪贴板中的地址文本，以及复制订单坐标。
      </view>
      <view class="p">二、我们如何使用信息</view>
      <view class="p">
        仅用于实现上述功能，不会用于广告推送，也不会向第三方出售或共享。
        支付由微信支付完成，平台不接触你的支付账户信息。
      </view>
      <view class="p">三、存储与安全</view>
      <view class="p">
        账号与订单信息保存期限为实现处理目的所必要的最短时间，法律法规另有规定的除外。
        敏感字段（如身份证件、学号）加密存储。
      </view>
      <view class="p">四、你的权利</view>
      <view class="p">
        你可以查询、更正、删除个人信息，或申请注销账号。
        注销申请受理后 15 个工作日内完成核查与处理。
      </view>
      <view class="p">五、联系我们</view>
      <view class="p">客服电话：18865278086（服务时间 9:00-21:00）</view>
    </view>

    <view class="foot">更新日期：2026-12-14</view>
  </view>
</template>

<script setup lang="ts">
import { ref } from 'vue'
import { onLoad } from '@dcloudio/uni-app'

const tab = ref(1)

onLoad((q: any) => {
  const t = Number(q?.tab)
  if (t === 2) tab.value = 2
})
</script>

<style scoped>
.page { padding: 20rpx; min-height: 100vh; background: #f5f6f8; }
.tabs { display: flex; background: #fff; border-radius: 16rpx; padding: 8rpx; margin-bottom: 20rpx; }
.tab { flex: 1; text-align: center; padding: 18rpx 0; font-size: 28rpx; color: #6b7280; border-radius: 12rpx; }
.tab.on { background: #fff4ee; color: #c2410c; font-weight: 600; }
.card { background: #fff; border-radius: 20rpx; padding: 28rpx; }
.title { font-size: 34rpx; font-weight: 700; margin-bottom: 20rpx; }
.p { font-size: 27rpx; line-height: 1.8; color: #3f4750; margin-bottom: 14rpx; }
.foot { margin-top: 24rpx; text-align: center; font-size: 24rpx; color: #9aa0a6; }
</style>
