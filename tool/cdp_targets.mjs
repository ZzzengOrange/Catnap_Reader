// 列出当前 App 内所有 WebView 的 DevTools target，并逐个求值，
// 判断哪个是「活的主页」、哪个是残留的空实例。
//
//   node tool/cdp_targets.mjs [port]
//
// 依赖：`adb forward tcp:9223 localabstract:webview_devtools_remote_<pid>`
// 用途：headless 交接后如果出现 2 个 target，用它区分
//   - 活实例：window.frameApi 是 object，innerWidth=360
//   - 残留实例：about:blank、frameApi undefined
const port = process.argv[2] ?? '9223';

function evaluate(wsUrl, expression) {
  return new Promise((resolve) => {
    const ws = new WebSocket(wsUrl);
    const timer = setTimeout(() => {
      try { ws.close(); } catch (_) {}
      resolve({ error: 'timeout' });
    }, 4000);
    ws.addEventListener('open', () => {
      ws.send(JSON.stringify({
        id: 1,
        method: 'Runtime.evaluate',
        params: { expression, returnByValue: true },
      }));
    });
    ws.addEventListener('message', (ev) => {
      clearTimeout(timer);
      const msg = JSON.parse(ev.data);
      if (msg.id !== 1) return;
      try { ws.close(); } catch (_) {}
      resolve({ value: msg.result?.result?.value });
    });
    ws.addEventListener('error', () => {
      clearTimeout(timer);
      resolve({ error: 'ws-error' });
    });
  });
}

const list = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json();
console.log(`targets: ${list.length}`);
for (const [i, t] of list.entries()) {
  const probe = t.webSocketDebuggerUrl
    ? await evaluate(
        t.webSocketDebuggerUrl,
        'JSON.stringify({frameApi: typeof window.frameApi, bridge: typeof window.FlutterBridge, w: window.innerWidth, h: window.innerHeight, url: document.URL})',
      )
    : { error: 'no ws url' };
  console.log(`#${i} type=${t.type} id=${String(t.id).slice(0, 8)} url=${t.url || '(empty)'}`);
  console.log(`   probe=${probe.value ?? probe.error}`);
}
