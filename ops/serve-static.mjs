// 本地静态托管：托管前端构建产物，并把 /api、/uploads 代理到后端。
// 用法: node serve-static.mjs <port> <rootDir> [backendBase] [mountPath]
//
// mountPath 默认为 '/'。托管 H5 时必须传 '/h5/'：
// H5 用 Vite base=/h5/ 构建（线上由 Nginx 的 location /h5/ 托管），
// index.html 里的资源写成 /h5/assets/xxx，若不按该前缀挂载，
// 浏览器请求 /h5/assets/xxx 会命中下面的 index.html 回落并拿到 HTML，
// 表现为「资源 200 但 content-type 是 text/html」→ 页面白屏。
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';

const port = Number(process.argv[2] || 5176);
const root = path.resolve(process.argv[3] || '.');
const backend = process.argv[4] || 'http://127.0.0.1:8082';
// 规范化挂载路径：'h5'、'/h5'、'/h5/' 都归一成 '/h5'
const rawMount = process.argv[5] || '/';
const mount =
  rawMount === '/'
    ? '/'
    : '/' + rawMount.replace(/^\/+|\/+$/g, '');

const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.gif': 'image/gif',
  '.svg': 'image/svg+xml',
  '.ico': 'image/x-icon',
  '.wav': 'audio/wav',
  '.mp3': 'audio/mpeg',
  '.woff': 'font/woff',
  '.woff2': 'font/woff2',
  '.ttf': 'font/ttf',
  '.map': 'application/json; charset=utf-8',
  '.txt': 'text/plain; charset=utf-8',
};

const server = http.createServer((req, res) => {
  const url = new URL(req.url, 'http://localhost');

  if (url.pathname.startsWith('/api') || url.pathname.startsWith('/uploads')) {
    const target = new URL(url.pathname + url.search, backend);
    const headers = { ...req.headers, host: target.host };
    const upstream = http.request(
      {
        hostname: target.hostname,
        port: target.port,
        path: target.pathname + target.search,
        method: req.method,
        headers,
      },
      (up) => {
        res.writeHead(up.statusCode || 502, up.headers);
        up.pipe(res);
      },
    );
    upstream.on('error', () => {
      res.writeHead(502, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ code: 502, msg: 'backend unreachable' }));
    });
    req.pipe(upstream);
    return;
  }

  // ---- 按 mountPath 前缀托静态资源 ----
  let pathname = decodeURIComponent(url.pathname);

  if (mount !== '/') {
    // 未带挂载前缀的请求（如 /assets/x.js）说明构建产物 base 与挂载不符，
    // 直接 404 提示，避免回落成 index.html 让人误判「资源正常」。
    if (pathname === '/' || pathname === mount || pathname === mount + '/') {
      pathname = '/index.html';
    } else if (pathname.startsWith(mount + '/')) {
      pathname = pathname.slice(mount.length);
    } else {
      res.writeHead(404, { 'Content-Type': 'text/plain; charset=utf-8' });
      res.end('not found (mounted at ' + mount + ')');
      return;
    }
  }

  let filePath = path.join(root, pathname);
  if (pathname === '/' || !path.extname(filePath)) filePath = path.join(root, 'index.html');
  fs.readFile(filePath, (err, data) => {
    if (err) {
      fs.readFile(path.join(root, 'index.html'), (err2, html) => {
        if (err2) {
          res.writeHead(404);
          res.end('not found');
          return;
        }
        res.writeHead(200, { 'Content-Type': MIME['.html'] });
        res.end(html);
      });
      return;
    }
    res.writeHead(200, {
      'Content-Type': MIME[path.extname(filePath).toLowerCase()] || 'application/octet-stream',
    });
    res.end(data);
  });
});

server.listen(port, '127.0.0.1', () =>
  console.log(`serving ${root} on http://127.0.0.1:${port}  (api -> ${backend})`),
);

// 被启动器/终端误发 Ctrl+C 时不要退出（否则整套前端会静默掉线）。
// 需要停服务请用 ops/dev-windows.ps1 stop。
for (const sig of ['SIGINT', 'SIGBREAK', 'SIGHUP']) {
  process.on(sig, () => {
    console.log(`[serve-static] ignored ${sig}, still serving on :${port}`);
  });
}

