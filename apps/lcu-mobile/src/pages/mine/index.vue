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
    <!--
      昵称必须用 form 包住：
      微信「用微信昵称」是系统直接填进输入框，不会触发 input 事件，
      页面上的 nickname 变量仍是旧值，只有 blur / form submit 才拿得到真实输入值。
      所以除了失焦自动保存，再给一个「同步」提交按钮兜底，保证一定存得下来。
    -->
    <form @submit="onNickSubmit">
      <view class="head">
        <!-- 微信「头像昵称填写能力」：点头像选微信头像，点昵称可直接带出微信昵称 -->
        <button class="avatar avatar-btn" open-type="chooseAvatar" @chooseavatar="onChooseAvatar">
          <image v-if="avatarUrl" :src="avatarUrl" class="avatar-img" mode="aspectFill" />
          <text v-else>{{ (nickname || '同').slice(0, 1) }}</text>
        </button>
        <view class="hinfo">
          <view class="nickrow">
            <input
              class="nick nick-input"
              type="nickname"
              name="nickname"
              :value="nickname"
              :focus="nickFocus"
              placeholder="点击设置昵称"
              maxlength="20"
              @blur="onNickBlur"
              @confirm="onNickBlur"
            />
            <button class="nick-sync" form-type="submit">同步</button>
          </view>
          <view class="role">{{ roleLabel }}端 · 点头像/昵称可带出微信资料<text class="album-link" @click.stop="pickFromAlbum"> · 从相册选择</text></view>
          <!-- 新账号默认是「同学 XXXX」，明确告诉用户名字还没同步，并给一键入口 -->
          <view v-if="nickUnsynced" class="nick-tip" @click="startSyncNick">微信昵称未同步，点这里设置</view>
        </view>
      </view>
    </form>

    <!-- 未设置头像时给出明确引导：用户主动点一次即可获取微信头像 -->
    <view v-if="!avatarUrl" class="card setup">
      <view class="setup-title">完善资料</view>
      <view class="muted">点击下方按钮，使用你的微信头像与昵称</view>
      <button class="setup-cta" open-type="chooseAvatar" @chooseavatar="onChooseAvatar">获取微信头像</button>
      <view class="setup-album" @click="pickFromAlbum">或从相册选择</view>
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
      <!-- 商家入驻已改到后台管理端开通，小程序不再提供入口 -->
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

    <LoginSheet
      :visible="showLogin"
      tip="登录后即可查看订单、收货地址与优惠券"
      @close="showLogin = false"
      @success="onLoginOk"
    />
  </view>
</template>

<script setup lang="ts">
import { computed, ref } from 'vue'
import { onShow } from '@dcloudio/uni-app'
import AppTabBar from '../../components/AppTabBar.vue'
import LoginSheet from '../../components/LoginSheet.vue'
import { ROLE_LABEL, currentRole, currentUser, hasLogin, guard, logout, switchTo, syncCachedUser, type Role } from '../../utils/auth'
import { api, identityApi, merchantApi, riderApi, uploadImage } from '../../api'
import { hasConfiguredTemplate, requestSubscribe } from '../../utils/subscribe'

const role = ref<Role>(currentRole() || 'USER')
/** 是否已登录；false 时页面只渲染登录入口，避免「点我的就被强制登录」 */
const loggedIn = ref(hasLogin())
/** 登录弹层显隐 */
const showLogin = ref(false)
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
/** 点击「微信昵称未同步」时把焦点打到昵称框，微信才会弹出「用微信昵称」 */
const nickFocus = ref(false)
/** 还是注册时自动生成的「同学 XXXX」，说明没同步过微信昵称 */
const nickUnsynced = computed(() => /^同学\d{3,4}$/.test(nickname.value.trim()))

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

/** 游客点击「微信一键登录」：弹出底部登录卡片（不跳独立登录页） */
function goLogin() {
  showLogin.value = true
}

/** 登录成功：收起弹层并刷新页面数据 */
function onLoginOk() {
  showLogin.value = false
  refresh()
}

// ---------------- 头像 / 昵称同步 ----------------
// 微信自 2022 起废弃了 getUserProfile（返回匿名数据），官方推荐用「头像昵称填写能力」：
//   <button open-type="chooseAvatar">  选微信头像
//   <input type="nickname">            键盘上方直接带出微信昵称
// 两者都是用户明确授权的动作，符合隐私规范。

const avatarUrl = ref('')

/** 降级：部分基础库上 open-type="chooseAvatar" 不生效，用相册兜底 */
function pickFromAlbum() {
  uni.chooseImage({
    count: 1,
    sizeType: ['compressed'],
    success: async (res: any) => {
      const path = (res.tempFilePaths || [])[0]
      if (!path) return
      uni.showLoading({ title: '上传中…', mask: true })
      try {
        const up: any = await uploadImage(path)
        await applyAvatar(up?.url || '')
      } catch (err: any) {
        uni.showToast({ title: err?.message || '头像更新失败', icon: 'none' })
      } finally {
        uni.hideLoading()
      }
    }
  })
}

/** 选完微信头像：先上传到服务器拿永久地址，再保存 */
async function onChooseAvatar(e: any) {
  const tempPath = e?.detail?.avatarUrl
  if (!tempPath) return
  uni.showLoading({ title: '上传中…', mask: true })
  try {
    const up: any = await uploadImage(tempPath)
    await applyAvatar(up?.url || '')
  } catch (err: any) {
    uni.showToast({ title: err?.message || '头像更新失败', icon: 'none' })
  } finally {
    uni.hideLoading()
  }
}

/** 头像先本地生效再落库，失败回滚，避免「看着换好了其实没存上」 */
async function applyAvatar(url: string) {
  if (!url) return
  const prev = avatarUrl.value
  avatarUrl.value = url
  if (await saveProfile({ avatar: url })) {
    uni.showToast({ title: '头像已更新', icon: 'success' })
  } else {
    avatarUrl.value = prev
  }
}

/** 点「微信昵称未同步」：聚焦昵称框，微信会弹出「用微信昵称」快捷填入 */
function startSyncNick() {
  nickFocus.value = true
}

/** 昵称输入框失焦/确认：值有变化才保存。微信快捷填入不触发 input，但 blur 的 value 是真实输入值 */
async function onNickBlur(e: any) {
  nickFocus.value = false
  const v = String(e?.detail?.value ?? '').trim()
  if (!v || v === nickname.value) return
  await saveNickname(v)
}

/**
 * 点「同步」提交表单：从 e.detail.value.nickname 取输入框的当前值。
 * 这是微信官方推荐取昵称的方式——即使快捷填入没触发 input / blur，
 * 表单提交拿到的也一定是用户刚选好的昵称。
 */
async function onNickSubmit(e: any) {
  nickFocus.value = false
  const v = String(e?.detail?.value?.nickname ?? '').trim()
  if (!v) {
    uni.showToast({ title: '请先点昵称，选择微信昵称', icon: 'none' })
    return
  }
  if (v === nickname.value) {
    uni.showToast({ title: '昵称没有变化', icon: 'none' })
    return
  }
  await saveNickname(v)
}

/** 保存昵称：先更新界面，成功后写回本地登录快照，失败回滚 */
async function saveNickname(v: string) {
  const prev = nickname.value
  nickname.value = v
  if (await saveProfile({ nickname: v })) {
    uni.showToast({ title: '昵称已同步', icon: 'success' })
  } else {
    nickname.value = prev
  }
}

/**
 * 保存资料。并发保存（例如选头像的同时改昵称）不能互相丢弃：
 * 之前用一个 saving 开关直接 return，后发的昵称请求会被静默吞掉，
 * 表现就是「头像同步了，名字没同步」。PUT 只带本次改的字段，互不覆盖。
 */
async function saveProfile(patch: { nickname?: string; avatar?: string }): Promise<boolean> {
  try {
    await api.updateProfile(patch)
    // 关键：把新资料写回本地登录快照，否则其它页面仍显示登录时的默认昵称
    syncCachedUser(patch)
    return true
  } catch (err: any) {
    uni.showToast({ title: err?.message || '保存失败', icon: 'none' })
    return false
  }
}

onShow(async () => {
  await refresh()
})

async function refresh() {
  // 游客态直接展示登录入口，不强制跳转登录页
  loggedIn.value = hasLogin()
  const r = currentRole()
  if (!r || !loggedIn.value) return
  role.value = r
  const u = currentUser()
  nickname.value = u?.nickname || u?.realName || u?.username || ROLE_LABEL[r]
  avatarUrl.value = u?.avatar || ''
  // 先同步服务端资料，再渲染账号信息：否则骑手端会显示本地缓存里的旧昵称
  try {
    const p = await api.profile()
    if (p?.nickname) nickname.value = p.nickname
    if (p?.avatar) avatarUrl.value = p.avatar
    syncCachedUser({ nickname: p?.nickname, avatar: p?.avatar })
  } catch (e) {
    // 忽略：沿用本地缓存
  }
  await loadAccount()
  await loadIdentity()
}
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
/* 微信头像选择按钮：清掉 button 默认样式，让它看起来就是一个圆形头像 */
.avatar-btn {
  margin: 0; padding: 0; line-height: 1;
  border: none; background: #fdf2ea; overflow: hidden;
}
.avatar-btn::after { border: none; }
.avatar-img { width: 104rpx; height: 104rpx; border-radius: 50%; }
.nickrow { display: flex; align-items: center; gap: 16rpx; }
.nick-input {
  font-size: 34rpx; font-weight: 600; color: #1a1d21;
  height: 44rpx; min-height: 44rpx; line-height: 44rpx;
}
/* 表单提交按钮：清掉 button 默认样式，做成一个「同步」文字按钮 */
.nick-sync {
  margin: 0; padding: 0 18rpx; line-height: 1;
  height: 44rpx; min-height: 44rpx;
  display: flex; align-items: center;
  border: none; border-radius: 22rpx;
  background: #fdf2ea; color: #c2410c;
  font-size: 24rpx; font-weight: 600;
}
.nick-sync::after { border: none; }
.nick-tip { margin-top: 8rpx; font-size: 22rpx; color: #c2410c; }
.hinfo { flex: 1; }
.nick { font-size: 34rpx; font-weight: 600; }
.role {
  display: inline-block; margin-top: 8rpx;
  background: #fdf2ea; color: #c2410c;
  font-size: 22rpx; padding: 4rpx 16rpx; border-radius: 20rpx;}
.album-link { color: #3b7cf6; }
/* 未设置头像时的资料引导 */
.setup { text-align: center; padding: 32rpx 28rpx; }
.setup-title { font-size: 32rpx; font-weight: 700; margin-bottom: 8rpx; }
.setup-cta {
  margin-top: 24rpx; height: 84rpx; line-height: 84rpx;
  border-radius: 14rpx; background: #07c160; color: #fff;
  font-size: 30rpx; font-weight: 600;
}
.setup-cta::after { border: none; }
.setup-album { margin-top: 18rpx; font-size: 24rpx; color: #3b7cf6; }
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
