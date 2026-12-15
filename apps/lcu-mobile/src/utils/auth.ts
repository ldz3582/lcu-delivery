// 统一身份体系：用户 / 商家 / 骑手 / 管理员 共用一个小程序
// 角色存在本地，切换身份即换一套底部导航与首页。
import { http, getToken, setToken, clearToken } from './request'

export type Role = 'USER' | 'MERCHANT' | 'RIDER'

export interface LoginResp {
  token: string
  userId?: number
  role: string
  nickname?: string
  realName?: string
  username?: string
  avatar?: string
  phoneMask?: string
}

const ROLE_KEY = 'lcu_role'
const USER_KEY = 'lcu_user'
const OPENID_KEY = 'lcu_openid'
/**
 * 上一次的「用户端」会话快照。
 * 为什么需要：从商家/骑手切回用户端时，如果走 mock-login 会拿一个随机的
 * dev_xxx openid 建出一个全新账号，用户之前下的单、地址、优惠券全看不见。
 * 所以切回用户端一律恢复这份快照，不再重新登录。
 */
const PREV_USER_KEY = 'lcu_prev_user'
/** 每个角色记住上次选的演示账号（商家=哪家店，骑手=哪个骑手） */
const ACCOUNT_KEY = 'lcu_account_'

/** 每个角色的首页 */
export const HOME: Record<Role, string> = {
  USER: '/pages/index/index',
  MERCHANT: '/pages/merchant/orders',
  RIDER: '/pages/rider/pool'
}

export const ROLE_LABEL: Record<Role, string> = {
  USER: '用户',
  MERCHANT: '商家',
  RIDER: '骑手'
}

export const ROLE_DESC: Record<Role, string> = {
  USER: '点外卖、下单、看订单',
  MERCHANT: '接单、出餐、管理菜品',
  RIDER: '抢单、取餐、送达'
}

export function currentRole(): Role | '' {
  const r = (uni.getStorageSync(ROLE_KEY) || '') as Role | ''
  return r
}

export function currentUser(): LoginResp | null {
  return uni.getStorageSync(USER_KEY) || null
}

export function hasLogin(): boolean {
  return !!getToken() && !!currentRole()
}

/**
 * 把改过的头像 / 昵称同步回本地登录快照。
 *
 * 为什么必须有：昵称头像改完只存到了后端，而本地 `lcu_user` 还是「登录那一刻」的
 * 旧数据（注册时自动生成的「同学 XXXX」）。凡是用 currentUser() 渲染的名字——
 * 骑手端「骑手 XXX」、切换身份、下单页、商家端头像卡片——都会继续显示旧昵称，
 * 用户看到的就是「名字没同步」。这里连同「切回用户端」用的快照一起改掉。
 */
export function syncCachedUser(patch: Partial<LoginResp>): void {
  const clean: Partial<LoginResp> = {}
  Object.keys(patch || {}).forEach((k) => {
    const v = (patch as any)[k]
    if (v !== undefined && v !== null) (clean as any)[k] = v
  })
  if (!Object.keys(clean).length) return

  const cur = currentUser()
  if (cur) uni.setStorageSync(USER_KEY, { ...cur, ...clean })

  const prev = uni.getStorageSync(PREV_USER_KEY)
  if (prev && prev.user) {
    uni.setStorageSync(PREV_USER_KEY, { ...prev, user: { ...prev.user, ...clean } })
  }
}

function persist(resp: LoginResp, role: Role) {
  setToken(resp.token)
  uni.setStorageSync(ROLE_KEY, role)
  uni.setStorageSync(USER_KEY, resp)
  // 用户端会话存一份快照，切去商家/骑手再切回来时用它恢复，避免建新账号
  if (role === 'USER') uni.setStorageSync(PREV_USER_KEY, { token: resp.token, user: resp })
}

function deviceOpenid(): string {
  let openid = uni.getStorageSync(OPENID_KEY)
  if (!openid) {
    openid = 'dev_' + Math.random().toString(36).slice(2, 10)
    uni.setStorageSync(OPENID_KEY, openid)
  }
  return openid
}

export interface MockAccount {
  openid: string
  nickname?: string
  /** 商家 */
  shopId?: number
  shopName?: string
  campus?: number
  auditStatus?: number
  bizStatus?: number
  /** 骑手 */
  riderId?: number
  riderName?: string
  score?: number
}

/** 上次选的演示账号（没有就返回空串） */
export function savedOpenid(role: Role): string {
  return uni.getStorageSync(ACCOUNT_KEY + role) || ''
}

/** 演示账号列表：mock 环境才有数据，真实环境返回空数组，调用方自行降级 */
export async function fetchMockAccounts(role: Role): Promise<MockAccount[]> {
  try {
    return await http.get<MockAccount[]>('/api/auth/mock-accounts', { role }, { showError: false })
  } catch (e) {
    return []
  }
}

/**
 * 用户 / 商家 / 骑手：mock 登录（没有 AppID 也能跑通全流程）。
 * 传 openid 可指定「哪家店 / 哪个骑手」，不传用上次选的，再没有才用默认账号。
 */
export async function loginByRole(role: Role, openid?: string): Promise<LoginResp> {
  let oid = openid || savedOpenid(role)
  if (!oid) {
    if (role === 'MERCHANT') oid = 'mock_merchant'
    else if (role === 'RIDER') oid = 'mock_rider'
    else oid = deviceOpenid()
  }
  const resp = await http.post<LoginResp>('/api/auth/mock-login', { openid: oid, role })
  uni.setStorageSync(ACCOUNT_KEY + role, oid)
  persist(resp, role)
  return resp
}

/** 学号/工号登录（等同注册）：本地与演示环境使用，登录即完成校内身份核验 */
export async function loginByStuNo(stuNo: string): Promise<LoginResp> {
  const resp = await http.post<LoginResp>('/api/auth/stu-login', { stuNo: stuNo.trim() })
  persist(resp, 'USER')
  return resp
}

/** 真实微信登录：角色由后端账号决定 */
export async function loginByWechat(): Promise<LoginResp> {
  const code = await new Promise<string>((resolve, reject) => {
    uni.login({
      provider: 'weixin',
      success: (r: any) => (r.code ? resolve(r.code) : reject(new Error('微信未返回 code'))),
      fail: (e: any) => reject(e)
    })
  })
  const resp = await http.post<LoginResp>('/api/auth/login', { code }, { showError: false })
  const role = ((resp.role || 'USER') === 'ADMIN' ? 'USER' : (resp.role || 'USER')) as Role
  persist(resp, role)
  // 排查用：确认接口返回了什么、本地是否真的写进去了
  console.log('[lcu-login] 接口返回 role=' + resp.role + ' token长度=' + (resp.token ? resp.token.length : 0))
  console.log('[lcu-login] 写入后 token=' + (getToken() ? '有(' + getToken().length + ')' : '无') + ' 角色=' + (currentRole() || '(空)'))
  return resp
}

/**
 * 平台侧（H5 / 浏览器）登录第一步：跳公众号网页授权。
 * 后端没配公众号时返回 false，调用方退回学号登录。
 */
export async function startOAuthLogin(redirectUri: string): Promise<boolean> {
  const url = await http.get<string | null>(
    '/api/auth/oauth-url',
    { redirect: redirectUri },
    { showError: false }
  )
  if (!url) return false
  // #ifdef H5
  window.location.href = url
  // #endif
  // #ifndef H5
  // 非 H5（小程序/App）没有网页授权，统一返回 false 走原生登录
  return false
  // #endif
  return true
}

/** 平台侧登录第二步：授权回调带回的 code 换登录态 */
export async function finishOAuthLogin(code: string): Promise<LoginResp> {
  const resp = await http.post<LoginResp>('/api/auth/oauth-login', { code })
  persist(resp, 'USER')
  return resp
}

export function logout() {
  console.log('[lcu-logout] logout() 被调用，将清空登录态')
  clearToken()
  uni.removeStorageSync(PREV_USER_KEY)
  // 退出后回首页「游客态」而不是登录页：
  // 微信要求先让用户浏览，再由用户自己决定是否登录；
  // 直接弹登录页会再次触发「未浏览即要求授权登录」的驳回。
  uni.reLaunch({ url: HOME.USER })
}

/**
 * 切换身份。
 * 切回「用户」端时优先恢复上一次的用户会话——绝不能走 mock-login，
 * 那会用随机 dev_ openid 建出一个新账号，用户的订单/地址/券全"消失"。
 */
export async function switchTo(role: Role): Promise<void> {
  if (role === 'USER') {
    const prev = uni.getStorageSync(PREV_USER_KEY)
    if (prev && prev.token && prev.user) {
      setToken(prev.token)
      uni.setStorageSync(ROLE_KEY, 'USER')
      uni.setStorageSync(USER_KEY, prev.user)
      uni.reLaunch({ url: HOME.USER })
      return
    }
  }
  clearToken()
  await loginByRole(role)
  uni.reLaunch({ url: HOME[role] })
}

/**
 * 只要求「已登录」，不限定角色。
 *
 * 为什么需要：商家/骑手入驻是**任何用户都能发起**的（先申请、审核通过后才变成商家/骑手）。
 * 原来这些页面用 guard('MERCHANT') 守卫，导致普通用户根本打不开入驻页——
 * mock 环境靠切身份绕过了，生产环境（mock 关闭）就彻底进不去。
 */
export function requireLogin(): boolean {
  if (!getToken()) {
    uni.reLaunch({ url: '/pages/login/index' })
    return false
  }
  return true
}

/**
 * 在页面 onShow 里调用，返回 false 时页面不要再拉数据。
 */
export function guard(role: Role): boolean {
  const r = currentRole()
  const t = getToken()
  // 排查用：登录后被莫名打回登录页时，这行能直接看出是 token 丢了还是角色丢了
  console.log('[lcu-guard] 需要=' + role + ' 当前角色=' + (r || '(空)') + ' token=' + (t ? '有(' + t.length + ')' : '无'))
  if (!t || !r) {
    uni.reLaunch({ url: '/pages/login/index' })
    return false
  }
  if (r !== role) {
    uni.reLaunch({ url: HOME[r] || '/pages/login/index' })
    return false
  }
  return true
}
