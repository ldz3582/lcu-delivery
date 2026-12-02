import { defineConfig } from 'vite'
import uni from '@dcloudio/vite-plugin-uni'

/**
 * H5 构建基址：
 * 生产部署里 H5 挂在 Nginx 的 /h5/ 子路径（见 deploy/nginx/default.conf），
 * 必须设置 base，否则 index.html 里会写成绝对路径 /assets/xxx.js，
 * 浏览器会去主站根目录取（那是管理后台的目录），导致 404 白屏。
 *
 * 本地 dev / 预览仍用 /，不受影响；需要改子路径时用 VITE_H5_BASE 覆盖。
 */
export default defineConfig(({ mode }) => {
  const isBuild = mode === 'production'
  const base = process.env.VITE_H5_BASE || (isBuild ? '/h5/' : '/')
  return {
    base,
    plugins: [uni()],
    server: { port: 5173, host: '127.0.0.1' }
  }
})
