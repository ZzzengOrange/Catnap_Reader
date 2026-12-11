// 给 WebView 的渲染进程降速（CDP Emulation.setCPUThrottlingRate）。
//
// 用法：
//   node tool/cdp_throttle.mjs --rate 4 --hold 120     # 保持 120s，供矩阵脚本测量
//   node tool/cdp_throttle.mjs --rate 1                # 复位后退出
//   node tool/cdp_throttle.mjs --rate 4 --probe        # 跑固定负载，验证降速倍数
//
// 为什么必须 --hold：Emulation 覆盖是**会话级**的，WebSocket 一断就恢复 1x。
// 矩阵脚本用 `--hold` 起一个常驻进程，测完再杀。
//
// 前置：adb forward tcp:9223 localabstract:webview_devtools_remote_<pid>

const DEFAULT_PORT = 9223;

function parseArgs(argv) {
  const out = { port: DEFAULT_PORT, rate: 1, hold: 0, probe: false, match: null };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--port') out.port = Number(argv[++i]);
    else if (a === '--rate') out.rate = Number(argv[++i]);
    else if (a === '--hold') out.hold = Number(argv[++i]);
    else if (a === '--probe') out.probe = true;
    else if (a === '--match') out.match = argv[++i];
  }
  return out;
}

async function targets(port) {
  const res = await fetch(`http://127.0.0.1:${port}/json/list`);
  if (!res.ok) throw new Error(`GET /json/list → ${res.status}`);
  return res.json();
}

function pickTarget(list, match) {
  const pages = list.filter((t) => t.type === 'page' && t.webSocketDebuggerUrl);
  if (!pages.length) throw new Error('没有可调试的 page 目标（WebView 调试没开？）');
  if (!match) return pages[0];
  const hit = pages.find((t) => (t.url || '').includes(match));
  if (!hit) throw new Error(`没有匹配 "${match}" 的目标`);
  return hit;
}

// 固定负载：纯算术循环，避免 JIT 优化掉；返回耗时毫秒。
const PROBE_JS = `(() => {
  const t0 = performance.now();
  let x = 0;
  for (let i = 0; i < 20000000; i++) x = (x + i * 7) % 1000003;
  return JSON.stringify({ ms: Math.round(performance.now() - t0), x });
})()`;

const args = parseArgs(process.argv.slice(2));

let ws;
let nextId = 1;
const pending = new Map();

function send(method, params = {}) {
  return new Promise((resolve, reject) => {
    const id = nextId++;
    pending.set(id, { resolve, reject });
    ws.send(JSON.stringify({ id, method, params }));
  });
}

try {
  const list = await targets(args.port);
  const target = pickTarget(list, args.match);

  ws = new WebSocket(target.webSocketDebuggerUrl);
  await new Promise((resolve, reject) => {
    ws.onopen = resolve;
    ws.onerror = () => reject(new Error('WebSocket 连接失败'));
  });

  ws.onmessage = (ev) => {
    let msg;
    try { msg = JSON.parse(typeof ev.data === 'string' ? ev.data : String(ev.data)); } catch { return; }
    const p = pending.get(msg.id);
    if (!p) return;
    pending.delete(msg.id);
    if (msg.error) p.reject(new Error(msg.error.message));
    else p.resolve(msg.result);
  };

  await send('Emulation.setCPUThrottlingRate', { rate: args.rate });

  // sandbox iframe 是独立渲染进程（OOPIF），主会话的降速到不了它。
  // 用 flatten 自动附加，把同一倍率下发给每个子会话。
  let childSessions = 0;
  const applyToChild = (sessionId) => {
    ws.send(JSON.stringify({
      id: nextId++,
      method: 'Emulation.setCPUThrottlingRate',
      params: { rate: args.rate },
      sessionId,
    }));
    childSessions++;
  };
  const onAttached = (msg) => {
    if (msg.method === 'Target.attachedToTarget') {
      const sid = msg.params?.sessionId;
      if (sid) applyToChild(sid);
    }
  };
  ws.addEventListener('message', (ev) => {
    try { onAttached(JSON.parse(typeof ev.data === 'string' ? ev.data : String(ev.data))); } catch {}
  });
  try {
    await send('Target.setAutoAttach', {
      autoAttach: true,
      waitForDebuggerOnStart: false,
      flatten: true,
    });
  } catch (e) {
    console.error(`cdp_throttle: autoAttach 不可用（${e.message}）`);
  }

  if (args.probe) {
    const r = await send('Runtime.evaluate', {
      expression: PROBE_JS,
      returnByValue: true,
    });
    console.log(`rate=${args.rate} probe=${r.result?.value ?? 'n/a'}`);
  } else {
    console.log(`ready rate=${args.rate} children=${childSessions}`);
  }

  if (args.hold > 0) {
    // 保持会话，覆盖才持续生效
    await new Promise((resolve) => setTimeout(resolve, args.hold * 1000));
    try { ws.close(); } catch {}
    process.exit(0);
  }

  try { ws.close(); } catch {}
  process.exit(0);
} catch (e) {
  console.error(`cdp_throttle: ${e.message}`);
  try { ws?.close(); } catch {}
  process.exit(1);
}
