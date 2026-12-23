// Drives a hidden Electron window the way macOS drives T3 Code: CGEvent -> NSEvent -> the
// Chromium view's own keyDown:, and reads its accessibility tree from inside the process, so
// neither the Accessibility permission nor an unlocked screen is needed. The process's
// "general" pasteboard is swapped for a private one, so the user's clipboard is never touched.
const path = require("node:path");
const work = process.env.MURMUR_WORK;
const koffi = require(path.join(work, "electron/node_modules/koffi"));
const { app, BrowserWindow, Menu } = require("electron");

koffi.load("/System/Library/Frameworks/AppKit.framework/AppKit");
const objc = koffi.load("/usr/lib/libobjc.A.dylib");
const cg = koffi.load("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics");
const cf = koffi.load("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation");
const P = "void *";
const NSRange = koffi.struct("NSRange", { location: "uint64_t", length: "uint64_t" });
const cls = objc.func("objc_getClass", P, ["str"]);
const sel = objc.func("sel_registerName", P, ["str"]);
const send = (ret, ...args) => objc.func("objc_msgSend", ret, [P, P, ...args]);
const m = {
  p: send(P), pp: send(P, P), ppp: send(P, P, P), b: send("bool"), bp: send("bool", P), vp: send("void", P),
  vpp: send("void", P, P), i: send("int64_t"), s: send(P, "str"), utf8: send("str"), range: send(NSRange),
  fromRange: send(P, NSRange), later: send("void", P, P, "double"), pi: send(P, "int64_t"), vb: send("void", "bool"),
};
const S = new Map();
const $ = (name) => S.get(name) ?? (S.set(name, sel(name)), S.get(name));
const str = (text) => m.s(cls("NSString"), $("stringWithUTF8String:"), text);
const nsToJs = (value) => (value ? m.utf8(value, $("UTF8String")) : null);
const className = (value) => nsToJs(m.p(m.p(value, $("class")), $("description")));

const makeKey = cg.func("CGEventCreateKeyboardEvent", P, [P, "uint16_t", "bool"]);
const setText = cg.func("CGEventKeyboardSetUnicodeString", "void", [P, "uint64_t", "uint16_t *"]);
const setFlags = cg.func("CGEventSetFlags", "void", [P, "uint64_t"]);
const setTime = cg.func("CGEventSetTimestamp", "void", [P, "uint64_t"]);
const release = cf.func("CFRelease", "void", [P]);
const pool = objc.func("objc_autoreleasePoolPush", P, []);
const drain = objc.func("objc_autoreleasePoolPop", "void", [P]);

const FLAGS = { shift: 0x20002, option: 0x80020, command: 0x100008 };
const KEYS = { backspace: 51, left: 123, right: 124, v: 9 };

let callback; // Kept: AppKit calls it for as long as the process runs.
function privatePasteboard() {
  const board = m.p(m.pp(cls("NSPasteboard"), $("pasteboardWithName:"), str("murmur.typing-harness")), $("retain"));
  const method = objc.func("class_getClassMethod", P, [P, P])(cls("NSPasteboard"), $("generalPasteboard"));
  const proto = koffi.proto("void *GeneralPasteboard(void *, void *)");
  callback = koffi.register(() => board, koffi.pointer(proto));
  objc.func("method_setImplementation", P, [P, P])(method, callback);
  return board;
}

const wait = (ms) => new Promise((done) => setTimeout(done, ms));

let started;
async function open({ accessibility = true } = {}) {
  started ??= start();
  const { board, clipboard } = await started;
  const window = new BrowserWindow({
    show: false, width: 760, height: 420, x: -4000, y: 0, skipTaskbar: true, focusable: true,
    webPreferences: { backgroundThrottling: false, webSecurity: false, allowFileAccessFromFiles: true },
  });
  const contents = window.webContents;
  if (process.env.MURMUR_DEBUG) contents.on("console-message", (event) => console.error("page:", event.message));
  await window.loadFile(path.join(work, "page/murmur.html"));
  if (accessibility) app.setAccessibilitySupportEnabled(true);
  contents.debugger.attach("1.3");
  const cdp = (method, params = {}) => contents.debugger.sendCommand(method, params);
  await cdp("Emulation.setFocusEmulationEnabled", { enabled: true });
  const page = (code) => contents.executeJavaScript(code, true);
  for (let i = 0; i < 200 && !(await page("!!document.querySelector('.composer-tiptap')")); i++) await wait(50);
  await page(`harness.commandV = 0; document.addEventListener("keydown", (event) => {
    if (event.metaKey && event.code === "KeyV") harness.commandV++; }); 0`);
  contents.focus();

  const root = koffi.decode(window.getNativeWindowHandle(), P);
  const find = (view) => {
    if (className(view).startsWith("RenderWidgetHostViewCocoa")) return view;
    const children = m.p(view, $("subviews"));
    for (let i = 0; i < Number(m.i(children, $("count"))); i++) {
      const found = find(m.pi(children, $("objectAtIndex:"), i));
      if (found) return found;
    }
    return null;
  };
  const view = find(root);
  if (!view) throw new Error("no Chromium view");
  m.bp(m.p(view, $("window")), $("makeFirstResponder:"), view);

  const context = m.p(view, $("inputContext"));
  /** Key events reach AppKit's text substitution only while the view's input context is active. */
  const activateInput = () => m.p(context, $("activate"));
  const post = (keyCode, { flags = 0, text = null } = {}) => {
    const pooled = pool();
    for (const down of [true, false]) {
      const event = makeKey(null, keyCode, down);
      setFlags(event, 0x100 | flags);
      setTime(event, process.hrtime.bigint());
      if (text !== null) setText(event, text.length, Uint16Array.from([...Array(text.length).keys()].map((i) => text.charCodeAt(i))));
      const ns = m.pp(cls("NSEvent"), $("eventWithCGEvent:"), event);
      // From the run loop: called straight from JavaScript, Electron's own key hooks re-enter V8.
      m.later(view, $("performSelector:withObject:afterDelay:"), $(down ? "keyDown:" : "keyUp:"), ns, 0);
      release(event);
    }
    drain(pooled);
  };

  /** The focused element's accessibility answers, exactly what another process would be served. */
  const ax = {
    focused() {
      let element = m.p(view, $("accessibilityFocusedUIElement"));
      return element ?? null;
    },
    focusedKey: () => String(koffi.address(ax.focused())),
    attribute: (element, name) => m.pp(element, $("accessibilityAttributeValue:"), str(name)),
    settable: (element, name) => m.bp(element, $("accessibilityIsAttributeSettable:"), str(name)),
    set: (element, name, value) => m.vpp(element, $("accessibilitySetValue:forAttribute:"), value, str(name)),
    selectedRange(element) {
      const value = ax.attribute(element, "AXSelectedTextRange");
      if (!value) return null;
      const range = m.range(value, $("rangeValue"));
      return { location: Number(range.location), length: Number(range.length) };
    },
    setSelectedRange: (element, location, length) =>
      ax.set(element, "AXSelectedTextRange", m.fromRange(cls("NSValue"), $("valueWithRange:"), { location, length })),
    string(element, location, length) {
      const value = m.fromRange(cls("NSValue"), $("valueWithRange:"), { location, length });
      return nsToJs(m.ppp(element, $("accessibilityAttributeValue:forParameter:"), str("AXStringForRange"), value));
    },
    value: (element) => nsToJs(ax.attribute(element, "AXValue")),
    pooled(work) {
      const pooled = pool();
      try { return work(); } finally { drain(pooled); }
    },
  };

  return {
    window, contents, cdp, page, view, context, activateInput, ax, wait, className,
    text: (chunk) => post(0, { text: chunk }),
    key: (name, flags = 0) => post(KEYS[name], { flags }),
    /** Cmd-V: the page gets the key first, and only when it leaves it alone does the Edit menu paste. */
    async paste(text) {
      clipboard.writeText(text);
      const seen = await page("harness.commandV");
      post(KEYS.v, { flags: FLAGS.command });
      for (let i = 0; i < 400 && (await page("harness.commandV")) === seen; i++) await wait(1);
      m.later(view, $("performSelector:withObject:afterDelay:"), $("paste:"), null, 0);
    },
    pasteboardCount: () => Number(m.i(board, $("changeCount"))),
    close: () => app.quit(),
  };
}

async function start() {
  // Its own throwaway profile, so runs neither share state nor touch another Electron app's.
  const profile = require("node:fs").mkdtempSync(path.join(require("node:os").tmpdir(), "murmur-typing-"));
  app.setPath("userData", profile);
  app.on("quit", () => require("node:fs").rmSync(profile, { recursive: true, force: true }));
  Menu.setApplicationMenu(null);
  app.dock?.hide();
  app.setActivationPolicy?.("prohibited");
  await app.whenReady();
  const board = privatePasteboard();
  const { clipboard, session, powerSaveBlocker } = require("electron");
  powerSaveBlocker.start("prevent-app-suspension"); // App Nap otherwise stops a hidden window's timers.
  session.defaultSession.webRequest.onBeforeRequest((details, answer) =>
    answer({ cancel: !/^(file|data|blob|devtools|chrome)/.test(details.url) }));
  return { board, clipboard };
}

module.exports = { open, wait, FLAGS, app };
