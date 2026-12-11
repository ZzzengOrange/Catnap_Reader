// 触发 WebView 渲染进程崩溃（CDP Page.crash），用于验证 onRenderProcessGone 恢复。
//
//   node tool/cdp_crash.mjs
//
// 前置：adb forward tcp:9223 localabstract:webview_devtools_remote_<pid>
const port = Number(process.env.CDP_PORT || 9223);

const list = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json();
const page = list.find((t) => t.type === 'page' && t.webSocketDebuggerUrl);
if (!page) {
  console.error('cdp_crash: 没有可调试的 page 目标');
  process.exit(1);
}

const ws = new WebSocket(page.webSocketDebuggerUrl);
await new Promise((res, rej) => {
  ws.onopen = res;
  ws.onerror = () => rej(new Error('WebSocket 连接失败'));
});
ws.send(JSON.stringify({ id: 1, method: 'Page.crash' }));
// 崩溃后连接会被对端关闭，不等回包，直接退出
setTimeout(() => {
  console.log('cdp_crash: 已发送 Page.crash');
  process.exit(0);
}, 500);
