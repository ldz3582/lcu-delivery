<template>
  <view class="page">
    <!-- 游客态：不强制登录。用户先浏览，需要个人信息时再主动授权登录 -->
    <view v-if="!loggedIn" class="card">
      <view class="muted">登录后可查看订单、收货地址、优惠券与收藏</view>
      <view
        style="margin-top:24rpx;background:#c2410c;color:#fff;border-radius:16rpx;padding:24rpx;text-align:center;font-weight:600"
        @click="goLogin"
      >微信一键登录</view>
    </view>

    <template v-if="loggedIn">
    <view class="head">
      <view class="avatar">{{ (nickname || '同').slice(0, 1) }}</view>
      <view class="hinfo">
        <view class="nick">{{ nickname }}</view>
        <view class="role">{{ roleLabel }}端</view>
      </view>
    </view>

    <view v-if="role === 'USER'" class="card menu">
      <view class="item" @click="go('/pages/address/list')">
        <text>收货地址</text><text class="arrow">›</text>
      </view>
      <view class="item" @click="go('/pages/order/list')">
        <text>我的订单</text><text class="arrow">›</text>
      </view>
      <view class="item" @click="go('/pages/coupon/index')">
        <text>我的优惠券</text><text class="arrow">›</text>
      </view>
      <view class="item" @click="go('/pages/favorite/index')">
        <text>我的收藏</text><text class="arrow">›</text>
      </view>
      <view class="item" @click="onNotify">
        <view>
          <view>消息通知</view>
          <view class="muted">订单状态、优惠券提醒</view>
        </view>
        <text class="arrow">›</text>
      </view>
      <view class="item" @click="go('/pages/feedback/index')">
        <view>
          <view>意见反馈</view>
          <view class="muted">意见、投诉、支付问题都可以在这里提</view>
        </view>
        <text class="arrow">›</text>
      </view>
      <view class="item" @click="go('/pages/announcement/index')">
        <view>
          <view>平台公告</view>
          <view class="muted">平台通知、活动与配送调整</view>
        </view>
        <text class="arrow">›</text>
      </view>
      <!-- 入驻入口：任何用户都能申请，审核通过后自动升级为商家/骑手 -->
      <view class="item" @click="go('/pages/merchant/apply')">
        <view>
          <view>商家入驻</view>
          <view class="muted">提交店铺资料，审核通过后进入商家端</view>
        </view>
        <text class="arrow">›</text>
      </view>
      <view class="item" @click="go('/pages/rider/apply')">
        <view>
          <view>骑手入驻</view>
          <view class="muted">提交身份资料，审核通过后进入骑手端</view>
        </view>
        <text class="arrow">›</text>
      </view>
      <view class="item" @click="onContact">
        <view>
          <view>联系客服</view>
          <view class="muted">客服电话 / 邮箱</view>
        </view>
        <text class="arrow">›</text>
      </view>
    </view>

    <view v-if="role !== 'USER'" class="card menu">
      <view class="item" @click="switchAccount">
        <view>
          <view>{{ role === 'MERCHANT' ? '切换店铺' : '切换骑手账号' }}</view>
          <view class="muted">{{ accountName || '点击选择要进入的账号' }}</view>
        </view>
        <text class="arrow">›</text>
      </view>
      <view v-if="role === 'MERCHANT'" class="item" @click="go('/pages/merchant/apply')">
        <view>
          <view>入驻状态</view>
          <view class="muted">{{ merchantStatusText }}</view>
        </view>
        <text class="arrow">›</text>
      </view>
      <view v-if="role === 'RIDER'" class="item" @click="go('/pages/rider/apply')">
        <view>
          <view>骑手入驻状态</view>
          <view class="muted">{{ riderStatusText }}</view>
        </view>
        <text class="arrow">›</text>
      </view>
      <view v-if="role === 'MERCHANT'" class="item" @click="go('/pages/merchant/finance')">
        <view>
          <view>资金与提现</view>
          <view class="muted">余额、对账单、提现记录</view>
        </view>
        <text class="arrow">›</text>
      </view>
    </view>

    <!-- 需求：后台开关控制，默认隐藏；仅 identityApi.config().required === true 时展示 -->
    <view v-if="role === 'USER' && identityVisible" class="card">
      <view class="sec-title">校内身份</view>
      <view class="row between ident">
        <view>
          <text class="ident-state">
            {{ identity.verified ? '已核验 ' + (identity.stuNoMask || '') : '未核验' }}
          </text>
          <view class="muted ident-sub">
            {{ identity.required ? '平台已开启学号/工号核验，未核验无法下单' : '平台未开启核验，非本校人员也可下单' }}
          </view>
        </view>
        <text v-if="!identity.verified" class="ident-btn" @click="doVerify">
          {{ identity.required ? '去核验' : '可选核验' }}
        </text>
      </view>
    </view>

    <!-- 切换身份：仅内测 / mock 环境 -->
    <view v-if="mockLogin" class="card">
      <view class="sec-title">切换身份</view>
      <view class="grid">
        <view
          v-for="r in roleList"
          :key="r.key"
          :class="['chip', role === r.key ? 'on' : '']"
          @click="switchRole(r.key)"
        >
          <text class="cicon">{{ r.icon }}</text>
          <text class="cname">{{ r.label }}</text>
        </view>
      </view>
    </view>

    <!-- 本地联调提示：仅内测 / mock 环境 -->
    <view v-if="mockLogin" class="card">
      <view class="muted">当前环境：本地联调（模拟登录 / 模拟支付）</view>
      <view class="muted mt8">配置真实 AppID 后，登录会走微信 openid</view>
    </view>

    <view class="logout" @click="onLogout">退出登录</view>
    </template>

    <AppTabBar :role="role" />
  </view>
</template>

<script setup lang="ts">
import { computed, ref } from 'vue'
import { onShow } from '@dcloudio/uni-app'
import AppTabBar from '../../components/AppTabBar.vue'
import { ROLE_LABEL, currentRole, currentUser, hasLogin, guard, logout, switchTo, type Role } from '../../utils/auth'
import { api, identityApi, merchantApi, riderApi } from '../../api'
import { hasConfiguredTemplate, requestSubscribe } from '../../utils/subscribe'

const role = ref<Role>(currentRole() || 'USER')
/** 是否已登录；false 时页面只渲染登录入口，避免「点我的就被强制登录」 */
const loggedIn = ref(hasLogin())
/**
 * 后端是否 mock 环境（生产为 false）。
 * false 时隐藏「切换身份」和「当前环境：本地联调」两块内测内容——
 * 这些对真实用户毫无意义，审核员看到会直接判定为「未完成开发」。
 * 默认 true：请求失败时保持原行为，不会误藏功能。
 */
const mockLogin = ref(true)
const nickname = ref('')
const merchantStatusText = ref('查看入驻资料与审核进度')
const riderStatusText = ref('查看骑手入驻资料与审核进度')
const identity = ref<{ required: boolean; verified: boolean; stuNoMask?: string | null }>({ required: false, verified: false })
/** 身份认证卡片可见性：默认 false，只有后台 required=true 才展示 */
const identityVisible = ref(false)

const roleLabel = computed(() => ROLE_LABEL[role.value] || '用户')
const accountName = ref('')

/** 商家显示当前店铺名，骑手显示昵称，方便确认「我现在是哪个账号」 */
async function loadAccount() {
  if (role.value === 'MERCHANT') {
    // 用 status 接口：没店时返回 applied=false，不会再命中 /api/merchant/shop 的 404 提示
    try {
      const st = await merchantApi.status()
      accountName.value = st?.applied ? (st.name || '') : ''
      if (!st?.applied) merchantStatusText.value = '尚未入驻，点击提交资料'
      else if (st.auditStatus === 0) merchantStatusText.value = '审核中，请等待平台审核'
      else if (st.auditStatus === 2) merchantStatusText.value = '已驳回：' + (st.rejectReason || '请修改资料后重新提交')
      else merchantStatusText.value = '已通过，可开始接单'
    } catch {
      accountName.value = ''
      merchantStatusText.value = '查看入驻资料与审核进度'
    }
  } else if (role.value === 'RIDER') {
    const u = currentUser()
    accountName.value = u?.nickname ? '骑手 ' + u.nickname : ''
    try {
      const rst = await riderApi.status()
      if (!rst?.applied) riderStatusText.value = '尚未提交入驻申请'
      else if (rst.auditStatus === 0) riderStatusText.value = '审核中，请等待平台审核'
      else if (rst.auditStatus === 2) riderStatusText.value = '已驳回：' + (rst.rejectReason || '请修改资料后重新提交')
      else riderStatusText.value = '已通过，可开始抢单'
    } catch (e) {
      riderStatusText.value = '查看骑手入驻资料与审核进度'
    }
  }
}

/** 换一家店 / 换一个骑手：回到登录页的账号选择 */
function switchAccount() {
  uni.reLaunch({ url: '/pages/login/index?role=' + role.value })
}

const roleList: { key: Role; label: string; icon: string }[] = [
  { key: 'USER', label: '用户', icon: '🍜' },
  { key: 'MERCHANT', label: '商家', icon: '🏪' },
  { key: 'RIDER', label: '骑手', icon: '🛵' }
]

function go(url: string) {
  uni.navigateTo({ url })
}

/**
 * 联系客服。
 * 号码必须与「用户隐私保护指引」里填写的联系方式一致，且真实可接通 ——
 * 审核会点开这里核对，写占位号码（如 400-000-0000）属于「客服信息不实」。
 */
const CONTACT_PHONE = '18865278086'
const CONTACT_HOURS = '9:00-21:00'

function onContact() {
  uni.showModal({
    title: '联系客服',
    content: `客服电话：${CONTACT_PHONE}\n服务时间：${CONTACT_HOURS}`,
    confirmText: '拨打',
    cancelText: '关闭',
    success: (r) => {
      if (!r.confirm) return
      uni.makePhoneCall({
        phoneNumber: CONTACT_PHONE,
        fail: () => uni.showModal({
          title: '暂时无法拨号',
          content: `请手动拨打客服电话：${CONTACT_PHONE}（服务时间 ${CONTACT_HOURS}）`,
          showCancel: false
        })
      })
    }
  })
}

/** 消息通知：后台没配模板时只提示，不弹授权框、不报错 */
async function onNotify() {
  try {
    const configured = await hasConfiguredTemplate(['order_status', 'coupon'])
    if (!configured) {
      uni.showToast({ title: '后台未配置订阅模板，暂不可用', icon: 'none' })
      return
    }
    const opened = await requestSubscribe(['order_status', 'coupon'])
    if (!opened) {
      uni.showToast({ title: '未开启，可在小程序设置中开启通知', icon: 'none' })
    } else {
      uni.showToast({ title: '已申请消息通知', icon: 'none' })
    }
  } catch (e) {
    console.warn(e)
  }
}

async function switchRole(r: Role) {
  if (r === role.value) return
  const label = ROLE_LABEL[r]
  const ok = await new Promise<boolean>((resolve) => {
    uni.showModal({
      title: '切换身份',
      content: `切换到「${label}」端？`,
      success: (x) => resolve(!!x.confirm)
    })
  })
  if (!ok) return
  try {
    await switchTo(r)
  } catch (e) {
    console.warn(e)
  }
}

async function loadIdentity() {
  try {
    // 用公开的 config 决定是否展示，避免后台关闭核验时仍显示「校内身份」卡片
    const cfg = await identityApi.config()
    // 生产环境收起内测内容（切换身份 / 本地联调提示）
    if (typeof (cfg as any)?.mockLogin === 'boolean') {
      mockLogin.value = (cfg as any).mockLogin
    }
    identityVisible.value = cfg?.required === true
    if (!identityVisible.value) return
    identity.value = (await identityApi.status()) as any
  } catch (e) {
    identityVisible.value = false
  }
}

function doVerify() {
  uni.showModal({
    title: '校内身份核验',
    editable: true,
    placeholderText: '请输入学号或工号（6~20 位字母数字）',
    success: async (x: any) => {
      if (!x.confirm) return
      const no = (x.content || '').trim()
      if (!no) {
        uni.showToast({ title: '请输入学号/工号', icon: 'none' })
        return
      }
      try {
        const r = await identityApi.verify(no)
        uni.showToast({ title: '核验成功', icon: 'success' })
        identity.value = { required: identity.value.required, verified: true, stuNoMask: (r as any).stuNoMask }
      } catch (e) {
        // request 层已提示原因
      }
    }
  })
}

function onLogout() {
  uni.showModal({
    title: '退出登录',
    content: '确定退出当前身份？',
    success: (x) => { if (x.confirm) logout() }
  })
}

/** 游客点击「微信一键登录」：用户主动发起，才进登录页 */
function goLogin() {
  uni.navigateTo({ url: '/pages/login/index' })
}

onShow(async () => {
  // 游客态直接展示登录入口，不强制跳转登录页
  loggedIn.value = hasLogin()
  const r = currentRole()
  if (!r || !loggedIn.value) return
  role.value = r
  const u = currentUser()
  nickname.value = u?.nickname || u?.realName || u?.username || ROLE_LABEL[r]
  await loadAccount()
  await loadIdentity()
  if (r === 'USER') {
    try {
      const p = await api.profile()
      if (p?.nickname) nickname.value = p.nickname
    } catch (e) {
      // 忽略
    }
  }
})
</script>

<style scoped>
.page { padding: 20rpx; }
.head {
  display: flex; align-items: center; gap: 24rpx;
  background: #fff; border-radius: 20rpx; padding: 32rpx; margin-bottom: 20rpx;
}
.avatar {
  width: 104rpx; height: 104rpx; border-radius: 50%;
  background: #fdf2ea; color: #c2410c;
  display: flex; align-items: center; justify-content: center;
  font-size: 42rpx; font-weight: 700;
}
.hinfo { flex: 1; }
.nick { font-size: 34rpx; font-weight: 600; }
.role {
  display: inline-block; margin-top: 8rpx;
  background: #fdf2ea; color: #c2410c;
  font-size: 22rpx; padding: 4rpx 16rpx; border-radius: 20rpx;
}
.menu .item {
  display: flex; justify-content: space-between; align-items: center;
  padding: 26rpx 4rpx; border-bottom: 1rpx solid #f2f3f5;
}
.menu .item:last-child { border-bottom: none; }
.arrow { color: #c3c7cc; }
.sec-title { font-size: 28rpx; font-weight: 600; margin-bottom: 18rpx; }
.ident { gap: 20rpx; }
.ident-state { font-size: 28rpx; font-weight: 600; }
.ident-sub { margin-top: 6rpx; }
.ident-btn { background: #fdf2ea; color: #c2410c; font-size: 24rpx; padding: 10rpx 24rpx; border-radius: 28rpx; }
.grid { display: flex; gap: 16rpx; }
.chip {
  flex: 1;
  display: flex; flex-direction: column; align-items: center; gap: 6rpx;
  padding: 20rpx 0;
  border-radius: 16rpx;
  background: #f7f8fa;
  border: 2rpx solid transparent;
}
.chip.on { background: #fdf2ea; border-color: #c2410c; }
.cicon { font-size: 36rpx; }
.cname { font-size: 22rpx; color: #4b5563; }
.chip.on .cname { color: #c2410c; font-weight: 600; }
.tip { margin-top: 18rpx; }
.mt8 { margin-top: 8rpx; }
.logout {
  margin-top: 30rpx;
  text-align: center;
  background: #fff;
  color: #dc2626;
  padding: 26rpx;
  border-radius: 20rpx;
  font-size: 28rpx;
}
</style>
