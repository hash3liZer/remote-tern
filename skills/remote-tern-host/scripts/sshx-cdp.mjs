#!/usr/bin/env node
// sshx-cdp.mjs - drive an sshx session (https://sshx.io/s/...#...) in Chrome/Edge over the DevTools protocol.
// Node 22+ (global WebSocket and fetch), no dependencies.
//
// Start a browser with a debugging port and its own profile first, e.g.
//   chrome --remote-debugging-port=9222 --user-data-dir=<dir> --window-size=1400,1000
//
// Usage:
//   node sshx-cdp.mjs open  --url LINK [--name agent]         open/join the session, ensure a terminal, screenshot
//   node sshx-cdp.mjs run   --url LINK "command" [--wait 3000] type the command + Enter, wait, screenshot
//   node sshx-cdp.mjs type  --url LINK "text"                   type text without Enter
//   node sshx-cdp.mjs key   --url LINK ctrl+c|enter|tab|esc|up|down
//   node sshx-cdp.mjs shot  --url LINK                          screenshot only
//   node sshx-cdp.mjs close --url LINK                          close the tab
// Options: --cdp http://127.0.0.1:9222  --out sshx-shot.png  --term N (0-based terminal; default: last)
// LINK may also come from SSHX_URL. Screenshots are PNG files; read them to see the terminal (it is a canvas).

const argv = process.argv.slice(2);
const opts = { cdp: process.env.SSHX_CDP || "http://127.0.0.1:9222", url: process.env.SSHX_URL || "", name: "agent", wait: 3000, out: "sshx-shot.png", term: -1 };
const pos = [];
for (let i = 0; i < argv.length; i++) {
  const a = argv[i];
  if (a.startsWith("--")) {
    const k = a.slice(2);
    const v = argv[++i];
    if (v === undefined) die(`missing value for ${a}`);
    opts[k] = ["wait", "term"].includes(k) ? Number(v) : v;
  } else pos.push(a);
}
const cmd = pos.shift() || "help";

function die(msg) {
  console.error(`error: ${msg}`);
  process.exit(1);
}
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

if (cmd === "help" || cmd === "-h" || cmd === "--help") {
  console.log("usage: node sshx-cdp.mjs open|run|type|key|shot|close --url LINK [text] [--cdp URL] [--wait MS] [--out FILE] [--term N] [--name NAME]");
  process.exit(0);
}
if (!opts.url) die("pass --url https://sshx.io/s/ID#KEY (or set SSHX_URL)");
let link;
try {
  link = new URL(opts.url);
} catch {
  die("--url is not a URL");
}
if (!link.hash) die("the sshx link must include its #key part");

async function targets() {
  const res = await fetch(`${opts.cdp}/json/list`).catch(() => null);
  if (!res || !res.ok) die(`no DevTools endpoint at ${opts.cdp}: start Chrome/Edge with --remote-debugging-port`);
  return res.json();
}

async function findOrOpen() {
  const same = (t) => {
    try {
      const u = new URL(t.url);
      return t.type === "page" && u.host === link.host && u.pathname === link.pathname;
    } catch {
      return false;
    }
  };
  let t = (await targets()).find(same);
  if (t) return { target: t, fresh: false };
  if (cmd !== "open" && cmd !== "run") die("no tab with this sshx session: run `open` first");
  const res = await fetch(`${opts.cdp}/json/new?${encodeURIComponent(opts.url)}`, { method: "PUT" });
  if (!res.ok) die(`could not open a tab: HTTP ${res.status}`);
  t = await res.json();
  return { target: t, fresh: true };
}

class Cdp {
  constructor(wsUrl) {
    this.ws = new WebSocket(wsUrl);
    this.id = 0;
    this.pending = new Map();
    this.ws.onmessage = (ev) => {
      const m = JSON.parse(typeof ev.data === "string" ? ev.data : Buffer.from(ev.data).toString());
      if (m.id && this.pending.has(m.id)) {
        const { resolve, reject } = this.pending.get(m.id);
        this.pending.delete(m.id);
        m.error ? reject(new Error(m.error.message)) : resolve(m.result);
      }
    };
  }
  open() {
    return new Promise((resolve, reject) => {
      this.ws.onopen = resolve;
      this.ws.onerror = () => reject(new Error("websocket error"));
    });
  }
  send(method, params = {}) {
    const id = ++this.id;
    this.ws.send(JSON.stringify({ id, method, params }));
    return new Promise((resolve, reject) => this.pending.set(id, { resolve, reject }));
  }
  async eval(expression) {
    const r = await this.send("Runtime.evaluate", { expression, awaitPromise: true, returnByValue: true });
    if (r.exceptionDetails) throw new Error(r.exceptionDetails.text);
    return r.result.value;
  }
  close() {
    this.ws.close();
  }
}

async function waitFor(c, expr, ms = 15000) {
  const end = Date.now() + ms;
  while (Date.now() < end) {
    if (await c.eval(expr).catch(() => false)) return true;
    await sleep(300);
  }
  return false;
}

async function ensureSession(c) {
  await waitFor(c, `!!document.querySelector('input[placeholder="Your name"], .xterm, button')`);
  const needsName = await c.eval(`!!document.querySelector('input[placeholder="Your name"]')`);
  if (needsName) {
    await c.eval(`(() => {
      const i = document.querySelector('input[placeholder="Your name"]');
      const set = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
      set.call(i, ${JSON.stringify(opts.name)});
      i.dispatchEvent(new Event('input', { bubbles: true }));
      const b = [...document.querySelectorAll('button')].find(b => b.textContent.trim() === 'Join');
      if (b) b.click(); else i.form?.requestSubmit();
    })()`);
    await sleep(1500);
  }
  const hasTerm = await waitFor(c, `!!document.querySelector('.xterm-helper-textarea')`, 5000);
  if (!hasTerm) {
    const clicked = await c.eval(`(() => {
      const b = document.querySelector('[aria-label="Create new terminal"], [title="Create new terminal"]');
      if (b) { b.click(); return true } return false })()`);
    if (!clicked) die("no terminal and no 'Create new terminal' button found");
    if (!(await waitFor(c, `!!document.querySelector('.xterm-helper-textarea')`, 10000))) die("terminal did not appear");
  }
}

async function focusTerminal(c) {
  const ok = await c.eval(`(() => {
    const t = [...document.querySelectorAll('.xterm-helper-textarea')];
    if (!t.length) return false;
    const el = t.at(${Number.isFinite(opts.term) ? opts.term : -1}) || t.at(-1);
    el.focus(); return true })()`);
  if (!ok) die("no terminal to type into");
}

const KEYS = {
  enter: { key: "Enter", code: "Enter", windowsVirtualKeyCode: 13, text: "\r" },
  tab: { key: "Tab", code: "Tab", windowsVirtualKeyCode: 9, text: "\t" },
  esc: { key: "Escape", code: "Escape", windowsVirtualKeyCode: 27 },
  up: { key: "ArrowUp", code: "ArrowUp", windowsVirtualKeyCode: 38 },
  down: { key: "ArrowDown", code: "ArrowDown", windowsVirtualKeyCode: 40 },
  "ctrl+c": { key: "c", code: "KeyC", windowsVirtualKeyCode: 67, modifiers: 2 },
  "ctrl+d": { key: "d", code: "KeyD", windowsVirtualKeyCode: 68, modifiers: 2 },
};

async function press(c, name) {
  const k = KEYS[name.toLowerCase()];
  if (!k) die(`unknown key ${name}; known: ${Object.keys(KEYS).join(", ")}`);
  await c.send("Input.dispatchKeyEvent", { type: "keyDown", ...k });
  await c.send("Input.dispatchKeyEvent", { type: "keyUp", ...k, text: undefined });
}

async function shot(c) {
  const r = await c.send("Page.captureScreenshot", { format: "png" });
  const { writeFile } = await import("node:fs/promises");
  const { resolve } = await import("node:path");
  const file = resolve(opts.out);
  await writeFile(file, Buffer.from(r.data, "base64"));
  console.log(file);
}

const { target, fresh } = await findOrOpen();
const c = new Cdp(target.webSocketDebuggerUrl);
await c.open();
try {
  if (cmd === "close") {
    await fetch(`${opts.cdp}/json/close/${target.id}`);
    console.log("closed");
  } else {
    if (fresh) {
      try {
        const { windowId } = await c.send("Browser.getWindowForTarget");
        await c.send("Browser.setWindowBounds", { windowId, bounds: { width: 1400, height: 1000 } });
      } catch {}
    }
    await c.send("Page.bringToFront").catch(() => {});
    if (cmd === "open" || fresh) await ensureSession(c);
    if (cmd === "run" || cmd === "type") {
      const text = pos.join(" ");
      if (!text) die(`${cmd} needs text`);
      await focusTerminal(c);
      await c.send("Input.insertText", { text }); // one insert: per-key typing drops characters
      if (cmd === "run") await press(c, "enter");
      await sleep(cmd === "run" ? opts.wait : 300);
    } else if (cmd === "key") {
      await focusTerminal(c);
      for (const k of pos) await press(c, k);
      await sleep(800);
    } else if (!["open", "shot"].includes(cmd)) die(`unknown command ${cmd}`);
    await shot(c);
  }
} finally {
  c.close();
}
