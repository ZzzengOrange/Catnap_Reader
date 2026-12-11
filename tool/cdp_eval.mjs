// 通过 WebView DevTools 协议在真机 WebView 里执行一段 JS，并把结果打回终端。
//
// 用法（先 `adb forward tcp:9223 localabstract:webview_devtools_remote_<pid>`）：
//   node tool/cdp_eval.mjs "JSON.stringify(window.__probe.gate)"
//   node tool/cdp_eval.mjs --list
//   node tool/cdp_eval.mjs --match __probe "Object.keys(window.__probe)"
//
// 为什么需要它：本机 `adb logcat -s flutter` 拿不到 Flutter 日志，
// 而 WebView DevTools 读的是**实际生效值**（getComputedStyle、内部状态），比界面打印更可靠。
// 只用 Node 内置能力（fetch + WebSocket），无需 npm 依赖。

const DEFAULT_PORT = 9223;

function parseArgs(argv) {
  const out = { port: DEFAULT_PORT, match: null, list: false, expr: null };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--list') out.list = true;
    else if (a === '--port') out.port = Number(argv[++i]);
    else if (a === '--match') out.match = argv[++i];
    else if (!out.expr) out.expr = a;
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
  const hit = pages.find(
    (t) => (t.url || '').includes(match) || (t.title || '').includes(match),
  );
  if (!hit) {
    throw new Error(
      `没有匹配 "${match}" 的目标，可选：${pages.map((p) => p.url).join(' | ')}`,
    );
  }
  return hit;
}

function evaluate(wsUrl, expression, timeoutMs = 15000) {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(wsUrl);
    const timer = setTimeout(() => {
      try { ws.close(); } catch {}
      reject(new Error(`CDP 超时 ${timeoutMs}ms`));
    }, timeoutMs);

    ws.onerror = (e) => {
      clearTimeout(timer);
      reject(new Error(`WebSocket 错误：${e?.message || e?.type || 'unknown'}`));
    };
    ws.onopen = () => {
      ws.send(
        JSON.stringify({
          id: 1,
          method: 'Runtime.evaluate',
          params: {
            expression,
            returnByValue: true,
            awaitPromise: true,
            userGesture: true,
          },
        }),
      );
    };
    ws.onmessage = (ev) => {
      let msg;
      try { msg = JSON.parse(typeof ev.data === 'string' ? ev.data : String(ev.data)); } catch { return; }
      if (msg.id !== 1) return;
      clearTimeout(timer);
      try { ws.close(); } catch {}
      if (msg.error) return reject(new Error(`CDP 错误：${msg.error.message}`));
      const r = msg.result || {};
      if (r.exceptionDetails) {
        return reject(
          new Error(
            `JS 异常：${r.exceptionDetails.exception?.description || r.exceptionDetails.text}`,
          ),
        );
      }
      resolve(r.result?.value !== undefined ? r.result.value : r.result);
    };
  });
}

const args = parseArgs(process.argv.slice(2));
try {
  const list = await targets(args.port);
  if (args.list) {
    for (const t of list) {
      console.log(`${t.type}\t${t.url}`);
    }
    process.exit(0);
  }
  if (!args.expr) {
    console.error('用法：node tool/cdp_eval.mjs [--port 9223] [--match 子串] "<JS 表达式>"');
    process.exit(2);
  }
  const target = pickTarget(list, args.match);
  const value = await evaluate(target.webSocketDebuggerUrl, args.expr);
  console.log(typeof value === 'string' ? value : JSON.stringify(value, null, 2));
} catch (e) {
  console.error(`cdp_eval: ${e.message}`);
  process.exit(1);
}
