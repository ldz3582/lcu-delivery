<template>
  <view v-if="visible" class="ls-mask" @click="onMask">
    <view class="ls-sheet" @click.stop>
      <view class="ls-head">
        <text class="ls-back" @click="close">‹</text>
        <text class="ls-title">{{ step === 'login' ? '登录' : '设置头像昵称' }}</text>
      </view>

      <!-- 第一步：授权登录 -->
      <block v-if="step === 'login'">
        <view class="ls-tip">{{ tip }}</view>

        <view class="ls-agree">
          <view :class="['ls-cb', agreed ? 'on' : '']" @click="agreed = !agreed">
            <text v-if="agreed">✓</text>
          </view>
          <view class="ls-agree-txt">
            已阅读并同意
            <text class="ls-link" @click.stop="openDoc('agreement')">《用户协议》</text>
            和
            <text class="ls-link" @click.stop="openDoc('privacy')">《隐私政策》</text>
          </view>
        </view>

        <view :class="['ls-btn', loading ? 'busy' : '']" @click="doLogin">
          {{ loading ? '登录中…' : '微信授权登录' }}
        </view>

        <view class="ls-foot">登录仅用于识别你的订单与收货地址，不会获取手机号</view>
      </block>

      <!-- 第二步：登录成功后，就地设置微信头像与昵称 -->
      <block v-else>
        <form @submit="onSubmit">
        <view class="ls-tip">使用你的微信头像与昵称，让商家和骑手认得你</view>

        <view class="ls-row">
          <button class="ls-avatar" open-type="chooseAvatar" @chooseavatar="onAvatar">
            <image v-if="avatar" :src="avatar" class="ls-img" mode="aspectFill" />
            <text v-else class="ls-ph">头像</text>
          </button>
          <view class="ls-col">
            <input
              class="ls-nick"
              type="nickname"
              name="nickname"
              :value="nickname"
              :focus="nickFocus"
              placeholder="点击设置昵称"
              maxlength="20"
              @blur="onNick"
              @confirm="onNick"
            />
            <view class="ls-hint2">点头像选微信头像 · 点昵称带出微信昵称</view>
          </view>
        </view>

        <view class="ls-album" @click="pickFromAlbum">或从相册选择头像</view>

        <!-- 必须用 form 提交收昵称：微信「用微信昵称」自动填入不会触发 input，
             页面里的 nickname 变量拿不到新值；点「完成」时由表单把输入框真实值带出来 -->
        <button class="ls-btn" form-type="submit">完成</button>
        <view class="ls-skip" @click="finish">暂不设置</view>
        </form>
      </block>
    </view>
  </view>
</template>

<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { loginByWechat, syncCachedUser } from '../utils/auth'
import { api, uploadImage } from '../api'

/**
 * 登录弹层（两步）：
 *   1) 勾选协议 → 微信授权登录（uni.login 静默拿 openid，不涉及手机号）
 *   2) 登录成功后就地设置头像昵称
 *
 * 为什么第二步放在弹层里：微信自 2022 起废弃 getUserProfile（只返回匿名数据），
 * 头像昵称必须由用户主动点一次（chooseAvatar 选头像 / type=nickname 带出昵称）。
 * 放在登录后同一个卡片里，用户不用再跳页面找入口。
 */
const props = defineProps<{ visible: boolean; tip?: string }>()
const emit = defineEmits<{ (e: 'close'): void; (e: 'success'): void }>()

const step = ref<'login' | 'profile'>('login')
const loading = ref(false)
const agreed = ref(false)

// 第二步的本地状态
const nickname = ref('')
const avatar = ref('')
const nickFocus = ref(false)

const tip = computed(() => props.tip || '登录后即可使用该功能')

watch(() => props.visible, (v) => {
  if (v) {
    // 每次打开都从第一步开始
    step.value = 'login'
    loading.value = false
    nickFocus.value = false
  }
})

function close() {
  if (loading.value) return
  emit('close')
}

function onMask() {
  close()
}

function openDoc(which: 'agreement' | 'privacy') {
  uni.navigateTo({ url: `/pages/agreement/index?tab=${which === 'privacy' ? 2 : 1}` })
}

async function doLogin() {
  if (loading.value) return
  if (!agreed.value) {
    uni.showToast({ title: '请先阅读并同意《用户协议》和《隐私政策》', icon: 'none' })
    return
  }
  loading.value = true
  try {
    await loginByWechat()
    emit('success')
    // 拉一次资料：已有头像就不再打扰用户
    let hasAvatar = false
    try {
      const p: any = await api.profile()
      nickname.value = p?.nickname || ''
      avatar.value = p?.avatar || ''
      // 把服务端资料写回本地登录快照，避免其它页面显示登录时的旧昵称
      syncCachedUser({ nickname: p?.nickname, avatar: p?.avatar })
      hasAvatar = !!avatar.value
    } catch (e) {
      // 忽略：按「未设置」处理
    }
    if (hasAvatar) {
      finish()
    } else {
      step.value = 'profile'
    }
  } catch (e: any) {
    uni.showModal({ title: '登录失败', content: e?.message || '请稍后重试', showCancel: false })
  } finally {
    loading.value = false
  }
}

// ---------------- 第二步：头像 / 昵称 ----------------

async function onAvatar(e: any) {
  const tempPath = e?.detail?.avatarUrl
  if (!tempPath) return
  await uploadAndSave(tempPath)
  nickFocus.value = true
}

function pickFromAlbum() {
  uni.chooseImage({
    count: 1,
    sizeType: ['compressed'],
    success: async (res: any) => {
      const path = (res.tempFilePaths || [])[0]
      if (path) await uploadAndSave(path)
    }
  })
}

async function uploadAndSave(path: string) {
  uni.showLoading({ title: '上传中…', mask: true })
  try {
    const up: any = await uploadImage(path)
    const url = up?.url || ''
    const prev = avatar.value
    avatar.value = url
    if (await save({ avatar: url })) {
      uni.showToast({ title: '头像已更新', icon: 'success' })
    } else {
      avatar.value = prev
    }
  } catch (err: any) {
    uni.showToast({ title: err?.message || '头像更新失败', icon: 'none' })
  } finally {
    uni.hideLoading()
  }
}

async function onNick(e: any) {
  const v = String(e?.detail?.value ?? '').trim()
  if (!v || v === nickname.value) return
  nickname.value = v
  await save({ nickname: v })
}

/**
 * 点「完成」提交表单：微信「用微信昵称」是系统直接填进输入框的，
 * 不会触发 input 事件，Vue 里的 nickname 仍是旧值；而 e.detail.value.nickname
 * 是输入框此刻的真实值，必须走表单提交才能保证把刚选的昵称保存下来。
 */
async function onSubmit(e: any) {
  const v = String(e?.detail?.value?.nickname ?? '').trim()
  if (v && v !== nickname.value) {
    nickname.value = v
    await save({ nickname: v })
  }
  finish()
}

/** 保存资料：不再用 saving 开关丢请求（头像上传途中改昵称会被静默吞掉） */
async function save(patch: { nickname?: string; avatar?: string }): Promise<boolean> {
  try {
    await api.updateProfile(patch)
    // 昵称 / 头像写回本地登录快照，其它页面（我的、骑手端、切换身份）立即同步
    syncCachedUser(patch)
    return true
  } catch (err: any) {
    uni.showToast({ title: err?.message || '保存失败', icon: 'none' })
    return false
  }
}

function finish() {
  emit('success')
  emit('close')
}
</script>

<style scoped>
.ls-mask {
  position: fixed;
  left: 0; right: 0; top: 0; bottom: 0;
  background: rgba(0, 0, 0, 0.45);
  display: flex;
  flex-direction: column;
  justify-content: flex-end;
  z-index: 999;
}
.ls-sheet {
  background: #fff;
  border-radius: 24rpx 24rpx 0 0;
  padding: 0 32rpx 48rpx;
  padding-bottom: calc(48rpx + env(safe-area-inset-bottom));
}
.ls-head {
  position: relative;
  display: flex;
  align-items: center;
  justify-content: center;
  height: 96rpx;
  border-bottom: 1rpx solid #f0f1f3;
}
.ls-back { position: absolute; left: 0; font-size: 44rpx; color: #333; line-height: 1; }
.ls-title { font-size: 32rpx; font-weight: 600; color: #1a1d21; }
.ls-tip {
  margin: 56rpx 0 40rpx;
  text-align: center;
  font-size: 30rpx;
  color: #1a1d21;
}
.ls-agree {
  display: flex;
  align-items: center;
  justify-content: center;
  margin-bottom: 32rpx;
}
.ls-cb {
  width: 34rpx; height: 34rpx;
  border-radius: 50%;
  border: 2rpx solid #c9ced6;
  display: flex; align-items: center; justify-content: center;
  margin-right: 12rpx;
  flex-shrink: 0;
}
.ls-cb.on { background: #07c160; border-color: #07c160; color: #fff; font-size: 24rpx; }
.ls-agree-txt { font-size: 26rpx; color: #6b7280; }
.ls-link { color: #3b7cf6; }
.ls-btn {
  margin: 0;
  padding: 0;
  border: none;
  height: 96rpx;
  line-height: 96rpx;
  border-radius: 16rpx;
  background: #07c160;
  color: #fff;
  font-size: 32rpx;
  font-weight: 600;
  display: flex;
  align-items: center;
  justify-content: center;
}
.ls-btn::after { border: none; }
.ls-btn.busy { opacity: 0.6; }
.ls-foot {
  margin-top: 24rpx;
  text-align: center;
  font-size: 22rpx;
  color: #9aa0a6;
}

/* 第二步：头像 + 昵称 */
.ls-row {
  display: flex;
  align-items: center;
  gap: 24rpx;
  padding: 8rpx 0 24rpx;
}
.ls-avatar {
  width: 112rpx; height: 112rpx;
  margin: 0; padding: 0; line-height: 1;
  border: none; overflow: hidden;
  border-radius: 50%;
  background: #fdf2ea;
  display: flex; align-items: center; justify-content: center;
}
.ls-avatar::after { border: none; }
.ls-img { width: 112rpx; height: 112rpx; border-radius: 50%; }
.ls-ph { color: #c2410c; font-size: 24rpx; }
.ls-col { flex: 1; }
.ls-nick {
  font-size: 32rpx; font-weight: 600; color: #1a1d21;
  height: 48rpx; min-height: 48rpx; line-height: 48rpx;
}
.ls-hint2 { font-size: 22rpx; color: #9aa0a6; margin-top: 6rpx; }
.ls-album {
  text-align: center;
  font-size: 24rpx;
  color: #3b7cf6;
  margin-bottom: 28rpx;
}
.ls-skip {
  margin-top: 20rpx;
  text-align: center;
  font-size: 26rpx;
  color: #9aa0a6;
}
</style>
