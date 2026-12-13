<template>
  <view class="page">
    <view class="brand">
      <view class="logo">聊</view>
      <view class="title">聊大外卖</view>
      <view class="muted">校内点餐 · 学生骑手配送</view>
    </view>

    <!-- 身份切换只在内测/mock 环境出现；生产环境商家/骑手通过微信登录后走入驻申请 -->
    <view v-if="mockLogin" class="tabs">
      <view
        v-for="r in visibleRoles"
        :key="r.key"
        :class="['tab', role === r.key ? 'on' : '']"
        @click="pickRole(r.key)"
      >{{ r.label }}</view>
    </view>

    <!-- 用户：微信登录为主 -->
    <view v-if="role === 'USER'" class="card">
      <!-- 学号输入框有两种用途：1) mock 环境的「学号登录」入口；2) 平台开启校内身份核验时，
           微信登录后仍需绑定学号。第二种在**生产环境也需要**，所以不能只按 mockLogin 隐藏。 -->
      <template v-if="mockLogin || requireIdentity">
        <view class="field">
          <text class="label">学号 / 工号</text>
          <input v-model="stuNo" placeholder="如 20211234567" maxlength="20" />
        </view>
        <view class="hint">
          {{ requireIdentity ? '平台已开启校内身份核验，微信登录后需绑定学号' : '输入学号即可登录，首次登录自动注册' }}
        </view>

        <!-- 「学号登录 / 注册」是内测通道，生产环境隐藏 -->
        <template v-if="mockLogin">
          <view class="btn" @click="doStuLogin">{{ loading ? '处理中…' : '学号登录 / 注册' }}</view>
          <view class="divider"><text>或</text></view>
        </template>
      </template>

      <view :class="['btn', mockLogin ? 'ghost' : '']" @click="doWxLogin">
        {{ loading ? '处理中…' : '微信一键登录' }}
      </view>
      <view class="hint center">登录后可浏览店铺、下单与查看订单</view>
    </view>

    <!-- 商家 / 骑手：选择账号后进入 -->
    <view v-else class="card">
      <view class="muted pick-title">
        {{ role === 'MERCHANT' ? '选择要进入的店铺：' : '选择骑手账号：' }}
      </view>

      <view v-if="accounts.length" class="acct-list">
        <view
          v-for="a in accounts"
          :key="a.openid"
          :class="['acct', picked === a.openid ? 'on' : '']"
          @click="picked = a.openid"
        >
          <view class="acct-main">
            <text class="acct-name">{{ role === 'MERCHANT' ? a.shopName : (a.riderName || a.nickname) }}</text>
            <text class="acct-sub">
              {{ a.openid }}
              <template v-if="role === 'MERCHANT' && a.auditStatus !== 1">· 待审核</template>
              <template v-else-if="role === 'MERCHANT' && a.bizStatus !== 1">· 休息中</template>
            </text>
          </view>
          <text v-if="picked === a.openid" class="acct-check">✓</text>
        </view>
      </view>
      <view v-else class="muted">
        暂无可用账号，请先在「我的」里提交{{ role === 'MERCHANT' ? '商家入驻' : '骑手入驻' }}申请
      </view>

      <view class="btn" @click="doStaffLogin">{{ loading ? '处理中…' : '进入' + ROLE_LABEL[role] + '端' }}</view>
      <view v-if="accounts.length" class="hint center">账号列表来自平台已开通的店铺 / 骑手</view>
    </view>

    <view class="foot">
      <text class="muted">校园配送服务由平台统一运营</text>
    </view>
  </view>
</template>

<script setup lang="ts">
import { ref, computed } from 'vue'
import { onLoad } from '@dcloudio/uni-app'
import {
  HOME,
  ROLE_LABEL,
  fetchMockAccounts,
  finishOAuthLogin,
  loginByRole,
  loginByStuNo,
  loginByWechat,
  startOAuthLogin,
  currentRole,
  savedOpenid,
  hasLogin,
  type MockAccount,
  type Role
} from '../../utils/auth'
import { identityApi } from '../../api'

const roles: { key: Role; label: string }[] = [
  { key: 'USER', label: '用户' },
  { key: 'MERCHANT', label: '商家' },
  { key: 'RIDER', label: '骑手' }
]

const role = ref<Role>('USER')
const stuNo = ref('')
const loading = ref(false)
const requireIdentity = ref(false)
const accounts = ref<MockAccount[]>([])
const picked = ref('')

/**
 * 后端是否 mock 环境（`/api/identity/config` 下发，生产为 false）。
 * false 时：隐藏「学号登录」与「商家/骑手」标签——这些内测入口在生产环境只会
 * 返回「当前环境未开启…」的技术错误，审核员看到会判定为「存在不可用功能」。
 * 默认 true，保证请求失败时保持原行为，不会把可用入口误藏。
 */
const mockLogin = ref(true)

/** 可切换的身份：生产环境只保留「用户」，商家/骑手通过微信登录后走入驻申请 */
const visibleRoles = computed(() =>
  mockLogin.value ? roles : roles.filter((r) => r.key === 'USER')
)

/** 切换身份时按角色拉演示账号：商家选店、骑手选人 */
async function pickRole(r: Role) {
  // 生产环境不允许切到商家/骑手（那需要真实入驻账号，不是这里选）
  if (!mockLogin.value && r !== 'USER') return
  role.value = r
  picked.value = ''
  accounts.value = []
  if (r === 'USER') return
  const list = await fetchMockAccounts(r)
  accounts.value = list
  const saved = savedOpenid(r)
  const hit = list.find((a) => a.openid === saved)
  picked.value = (hit || list[0])?.openid || ''
}

onLoad(async (q: any) => {
  // #ifdef H5
  // 公众号网页授权回调：URL 上带 code，直接换登录态
  if (q?.code) {
    loading.value = true
    try {
      await finishOAuthLogin(String(q.code))
      uni.reLaunch({ url: HOME.USER })
      return
    } catch (e) {
      uni.showToast({ title: '微信授权登录失败，请用学号登录', icon: 'none' })
    } finally {
      loading.value = false
    }
  }
  // #endif
  if (q?.role && ['USER', 'MERCHANT', 'RIDER'].includes(q.role)) role.value = q.role
  const cur = currentRole()
  if (cur) role.value = cur
  // 先拿平台开关：生产环境要先把「学号登录 / 商家 / 骑手」这些内测入口藏掉
  try {
    const cfg: any = await identityApi.config()
    requireIdentity.value = !!cfg.required
    if (typeof cfg.mockLogin === 'boolean') mockLogin.value = cfg.mockLogin
    console.log('[lcu-config] required=' + cfg.required + ' mockLogin=' + cfg.mockLogin)
  } catch (e) {
    requireIdentity.value = false
  }
  if (!mockLogin.value && role.value !== 'USER') role.value = 'USER'
  await pickRole(role.value)
})

async function doStuLogin() {
  if (loading.value) return
  const no = stuNo.value.trim()
  if (!no) {
    uni.showToast({ title: '请填写学号/工号', icon: 'none' })
    return
  }
  if (!/^[A-Za-z0-9]{6,20}$/.test(no)) {
    uni.showToast({ title: '学号/工号需为 6~20 位字母或数字', icon: 'none' })
    return
  }
  loading.value = true
  try {
    await loginByStuNo(no)
    uni.reLaunch({ url: HOME.USER })
  } catch (e) {
    // request 层已提示
  } finally {
    loading.value = false
  }
}

async function doWxLogin() {
  if (loading.value) return
  // #ifdef H5
  // 浏览器：走公众号网页授权（静默拿 openid，unionid 关联小程序账号）
  loading.value = true
  try {
    const redirect = window.location.origin + window.location.pathname
    const ok = await startOAuthLogin(redirect)
    if (!ok) {
      uni.showToast({ title: '平台未配置公众号，请用学号登录', icon: 'none' })
    }
  } catch (e) {
    uni.showToast({ title: '微信授权失败，请用学号登录', icon: 'none' })
  } finally {
    loading.value = false
  }
  return
  // #endif
  // #ifndef H5
  loading.value = true
  try {
    const resp = await loginByWechat()
    const r = ((resp.role || 'USER') === 'ADMIN' ? 'USER' : (resp.role || 'USER')) as Role
    // ⚠️ 身份核验**绝不能阻断登录**。
    // 项目设计是「拦截点在下单，而不是登录」（下单未核验返回 2005），
    // 原实现在登录后强制核验、失败就 logout()，导致：
    //   登录接口明明成功 → 因为没先填学号 → 被登出 → 弹回登录页，且现象像"登录失败"。
    // 现在改为：只有在用户主动填了学号时才顺手核验；没填就直接进首页，
    // 让下单时的 2005 拦截 + 「我的」页补核验兜底。
    if (requireIdentity && r === 'USER') {
      const no = stuNo.value.trim()
      if (no) {
        try {
          await identityApi.verify(no)
        } catch (e: any) {
          // 核验失败也不登出，只在控制台留痕；下单时会被后端挡下并提示
          console.warn('[lcu-login] 身份核验未通过：' + (e?.message || ''))
        }
      }
    }
    // 登录成功后先自检本地登录态：接口成功但 token/角色没存住时，
    // 直接跳到首页会被 guard 打回登录页，表现为「一直登不进去」且没有任何提示。
    // 这里把隐形故障显形，避免再来一次黑箱排查。
    if (!hasLogin()) {
      uni.showModal({
        title: '登录状态未保存',
        content: '接口返回成功，但本地没拿到 token 或角色（role=' + r + '）。请重试；若持续出现，请把这段提示发给开发者。',
        showCancel: false
      })
      return
    }
    uni.reLaunch({ url: HOME[r] || HOME.USER })
  } catch (e: any) {
    uni.showModal({
      title: '微信登录不可用',
      content: (e?.message || '未配置 AppSecret 时会这样') + '\n\n请先用「学号登录 / 注册」进入。',
      showCancel: false
    })
  } finally {
    loading.value = false
  }
  // #endif
}

async function doStaffLogin() {
  if (loading.value) return
  loading.value = true
  try {
    await loginByRole(role.value, picked.value || undefined)
    uni.reLaunch({ url: HOME[role.value] })
  } catch (e) {
    // request 层已提示
  } finally {
    loading.value = false
  }
}
</script>

<style scoped>
.page { padding: 90rpx 40rpx 60rpx; }
.pick-title { margin-bottom: 16rpx; }
.acct-list { max-height: 620rpx; overflow-y: auto; margin-bottom: 20rpx; }
.acct {
  display: flex; align-items: center; justify-content: space-between;
  padding: 20rpx 22rpx; margin-bottom: 12rpx; border-radius: 16rpx;
  background: #f7f8fa; border: 2rpx solid transparent;
}
.acct.on { border-color: #c2410c; background: #fff5ef; }
.acct-main { display: flex; flex-direction: column; }
.acct-name { font-size: 28rpx; color: #1f2328; font-weight: 600; }
.acct-sub { font-size: 22rpx; color: #9ca3af; margin-top: 4rpx; }
.acct-check { color: #c2410c; font-size: 32rpx; font-weight: 700; }
.brand { text-align: center; margin-bottom: 40rpx; }
.logo {
  width: 132rpx; height: 132rpx; border-radius: 32rpx; margin: 0 auto 20rpx;
  background: linear-gradient(135deg, #c2410c, #ea580c); color: #fff;
  display: flex; align-items: center; justify-content: center;
  font-size: 62rpx; font-weight: 700;
}
.title { font-size: 40rpx; font-weight: 700; }
.muted { color: #7a828c; font-size: 24rpx; margin-top: 8rpx; }

.tabs { display: flex; background: #f3f4f6; border-radius: 30rpx; padding: 6rpx; margin-bottom: 24rpx; }
.tab { flex: 1; text-align: center; padding: 16rpx; border-radius: 26rpx; font-size: 28rpx; color: #4b5563; }
.tab.on { background: #fff; color: #c2410c; font-weight: 600; }

.card { background: #fff; border-radius: 24rpx; padding: 28rpx; }
.field { display: flex; align-items: center; justify-content: space-between; padding: 18rpx 0; border-bottom: 1rpx solid #f2f3f5; }
.label { font-size: 28rpx; color: #4b5563; }
.field input { flex: 1; text-align: right; font-size: 30rpx; }
.hint { margin-top: 14rpx; font-size: 22rpx; color: #9ca3af; }
.hint.center { text-align: center; }

.btn {
  margin-top: 28rpx; background: #c2410c; color: #fff;
  text-align: center; padding: 26rpx; border-radius: 48rpx;
  font-size: 30rpx; font-weight: 600;
}
.btn.ghost { background: #fff; color: #c2410c; border: 2rpx solid #c2410c; }

.divider { text-align: center; margin: 24rpx 0 4rpx; color: #c3c7cc; font-size: 22rpx; }
.foot { margin-top: 40rpx; text-align: center; }
</style>
