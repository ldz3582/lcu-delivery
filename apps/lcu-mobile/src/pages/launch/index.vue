<template>
  <view class="launch">
    <view class="logo">聊</view>
    <view class="name">聊大外卖</view>
    <view class="muted">正在进入…</view>
  </view>
</template>

<script setup lang="ts">
import { onLoad } from '@dcloudio/uni-app'
import { currentRole, hasLogin, HOME } from '../../utils/auth'

onLoad(() => {
  const role = currentRole()
  const ok = hasLogin()
  console.log('[lcu-launch] 启动判断 hasLogin=' + ok + ' role=' + (role || '(空)'))
  if (ok && role && HOME[role]) {
    uni.reLaunch({ url: HOME[role] })
  } else {
    // 微信要求：不得在用户浏览功能前强制授权登录。
    // 未登录时进首页以「游客」身份浏览，用户主动触发放购物车/订单等操作时再引导登录。
    uni.reLaunch({ url: HOME.USER })
  }
})
</script>

<style scoped>
.launch {
  min-height: 100vh;
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  background: #f5f6f8;
}
.logo {
  width: 140rpx; height: 140rpx; border-radius: 32rpx;
  background: #c2410c; color: #fff;
  display: flex; align-items: center; justify-content: center;
  font-size: 64rpx; font-weight: 700;
}
.name { margin-top: 24rpx; font-size: 36rpx; font-weight: 700; }
.muted { margin-top: 12rpx; }
</style>
