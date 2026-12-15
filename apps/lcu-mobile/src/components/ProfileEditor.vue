<template>
  <view class="pe">
    <!-- 未设置头像：给一个明确的引导，用户点一次即可拿微信头像 -->
    <view v-if="!avatar" class="pe-setup">
      <view class="pe-setup-title">完善资料</view>
      <view class="pe-setup-tip">点击下方按钮，使用你的微信头像与昵称</view>
      <button class="pe-cta" open-type="chooseAvatar" @chooseavatar="onAvatar">
        获取微信头像
      </button>
      <view class="pe-album-link" @click="pickFromAlbum">或从相册选择</view>
    </view>

    <form v-else class="pe-form" @submit="onSubmit">
      <button class="pe-avatar" open-type="chooseAvatar" @chooseavatar="onAvatar">
        <image :src="avatar" class="pe-img" mode="aspectFill" />
      </button>
      <view class="pe-info">
        <input
          class="pe-nick"
          type="nickname"
          name="nickname"
          :value="nickname"
          :focus="nickFocus"
          placeholder="点击设置昵称"
          maxlength="20"
          @blur="onNick"
          @confirm="onNick"
        />
        <view class="pe-hint">
          点头像 / 昵称可带出微信资料
          <text class="pe-album" @click.stop="pickFromAlbum">或从相册选择</text>
          <!-- 微信「用微信昵称」不触发 input，只有 blur / form submit 拿得到真实值 -->
          <button class="pe-save" form-type="submit">保存昵称</button>
        </view>
      </view>
    </form>
  </view>
</template>

<script setup lang="ts">
import { ref } from 'vue'
import { onShow } from '@dcloudio/uni-app'
import { api, uploadImage } from '../api'
import { currentUser, syncCachedUser } from '../utils/auth'

/**
 * 头像昵称编辑卡片（用户端 / 商家端 / 骑手端共用）。
 *
 * 微信自 2022 起废弃 getUserProfile（返回匿名数据），官方推荐「头像昵称填写能力」：
 *   <button open-type="chooseAvatar"> 选微信头像
 *   <input type="nickname">           键盘上方直接带出微信昵称
 * 两者都需要用户明确点击授权，符合隐私规范。
 */
const nickname = ref('')
const avatar = ref('')
/** 头像选完后自动聚焦昵称输入框，引导用户顺手选微信昵称 */
const nickFocus = ref(false)

async function load() {
  const u: any = currentUser()
  nickname.value = u?.nickname || ''
  avatar.value = u?.avatar || ''
  try {
    const p: any = await api.profile()
    if (p?.nickname) nickname.value = p.nickname
    if (p?.avatar) avatar.value = p.avatar
    // 服务端为准，顺手把本地登录快照也更新，避免各页面显示旧昵称
    syncCachedUser({ nickname: p?.nickname, avatar: p?.avatar })
  } catch (e) {
    // 忽略：沿用本地缓存
  }
}

onShow(load)

/**
 * 降级：部分基础库版本上 open-type="chooseAvatar" 不生效（点按钮无反应）。
 * 提供一个「从相册选择」的兜底路径，保证头像功能在任何环境都能用。
 */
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

async function onAvatar(e: any) {
  const tempPath = e?.detail?.avatarUrl
  if (!tempPath) return
  uni.showLoading({ title: '上传中…', mask: true })
  try {
    const up: any = await uploadImage(tempPath)
    await applyAvatar(up?.url || '')
    // 顺手引导设置昵称
    nickFocus.value = true
  } catch (err: any) {
    uni.showToast({ title: err?.message || '头像更新失败', icon: 'none' })
  } finally {
    uni.hideLoading()
  }
}

async function applyAvatar(url: string) {
  if (!url) return
  const prev = avatar.value
  avatar.value = url
  if (await save({ avatar: url })) {
    uni.showToast({ title: '头像已更新', icon: 'success' })
  } else {
    avatar.value = prev
  }
}

async function onNick(e: any) {
  nickFocus.value = false
  const v = String(e?.detail?.value ?? '').trim()
  if (!v || v === nickname.value) return
  nickname.value = v
  await save({ nickname: v })
}

/** 点「保存昵称」提交表单：e.detail.value.nickname 是输入框此刻的真实值 */
async function onSubmit(e: any) {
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
  const prev = nickname.value
  nickname.value = v
  if (await save({ nickname: v })) {
    uni.showToast({ title: '昵称已同步', icon: 'success' })
  } else {
    nickname.value = prev
  }
}

/** 保存资料：不再用 saving 开关丢弃并发请求，成功后同步本地登录快照 */
async function save(patch: { nickname?: string; avatar?: string }): Promise<boolean> {
  try {
    await api.updateProfile(patch)
    syncCachedUser(patch)
    return true
  } catch (err: any) {
    uni.showToast({ title: err?.message || '保存失败', icon: 'none' })
    return false
  }
}
</script>

<style scoped>
.pe {
  display: flex;
  align-items: center;
  gap: 24rpx;
  background: #fff;
  border-radius: 20rpx;
  padding: 24rpx 28rpx;
  margin-bottom: 20rpx;
}
.pe-form {
  flex: 1;
  display: flex;
  align-items: center;
  gap: 24rpx;
}
.pe-avatar {
  width: 96rpx; height: 96rpx;
  margin: 0; padding: 0; line-height: 1;
  border: none; overflow: hidden;
  border-radius: 50%;
  background: #fdf2ea;
  display: flex; align-items: center; justify-content: center;
}
.pe-avatar::after { border: none; }
.pe-img { width: 96rpx; height: 96rpx; border-radius: 50%; }
.pe-ph { color: #c2410c; font-size: 38rpx; font-weight: 700; }
.pe-info { flex: 1; }
.pe-nick {
  font-size: 32rpx; font-weight: 600; color: #1a1d21;
  height: 44rpx; min-height: 44rpx; line-height: 44rpx;
}
.pe-hint { font-size: 22rpx; color: #9aa0a6; margin-top: 6rpx; }
.pe-album { color: #3b7cf6; margin-left: 12rpx; }
/* 表单提交按钮：清掉 button 默认样式，做成文字按钮 */
.pe-save {
  display: inline-flex; align-items: center;
  margin: 0 0 0 12rpx; padding: 0 14rpx;
  height: 38rpx; min-height: 38rpx; line-height: 1;
  border: none; border-radius: 19rpx;
  background: #fdf2ea; color: #c2410c;
  font-size: 22rpx; font-weight: 600;
}
.pe-save::after { border: none; }
/* 未设置头像时的引导态 */
.pe-setup { flex: 1; text-align: center; }
.pe-setup-title { font-size: 30rpx; font-weight: 700; color: #1a1d21; }
.pe-setup-tip { font-size: 24rpx; color: #9aa0a6; margin: 8rpx 0 20rpx; }
.pe-cta {
  margin: 0; padding: 0;
  height: 84rpx; line-height: 84rpx;
  border-radius: 14rpx;
  background: #07c160; color: #fff;
  font-size: 30rpx; font-weight: 600;
}
.pe-cta::after { border: none; }
.pe-album-link { margin-top: 18rpx; font-size: 24rpx; color: #3b7cf6; }
</style>
