/* CarrierGUI v2.0 - the panel drawn by DCS's own Chromium.
 *
 * The hook (carriergui-web.lua) sends the whole panel once ("full": every widget of
 * carrier-gui.dlg with its position, text, visibility and skin), then only what changed
 * ("diff"), about 15 times a second.  This page draws it and sends back clicks, typing
 * and the panel hotkeys.  Outside DCS (a normal browser) it shows demo-<name>.json
 * (?demo=marshall, stack, tower, lso, deckboss) if it is there, for previews.
 */
"use strict";

const IN_DCS = "edQuery" in window;
const stage = document.getElementById("stage");
const skinCss = document.getElementById("skins");
const note = document.getElementById("note");
const W = new Map();          // name -> { el, d: widget data }
const SK = {};                // skin id -> descriptor
let SIZE = [540, 940];

// ------------------------------------------------------------------ talking to Lua
function query(method, parameters, persistent, onOk) {
  if (!IN_DCS) return null;
  return window.edQuery({
    request: JSON.stringify({ method, ...(parameters || {}) }),
    persistent: !!persistent,
    onSuccess: r => { if (onOk) { try { onOk(JSON.parse(r)); } catch (e) { report("bad message: " + e); } } },
    onFailure: (code, msg) => { if (method !== "log") report(method + " failed: " + code + " " + msg); },
  });
}
function report(text) { query("log", { text: String(text) }); console.warn(text); }
window.addEventListener("error", e => report("page error: " + e.message + " @" + e.lineno));

// ------------------------------------------------------------------ skins
function rgba(c) {
  if (!c || typeof c !== "string" || c.length < 10) return null;
  const n = c.slice(2);
  const a = parseInt(n.slice(6, 8), 16) / 255;
  return `rgba(${parseInt(n.slice(0, 2), 16)},${parseInt(n.slice(2, 4), 16)},${parseInt(n.slice(4, 6), 16)},${+a.toFixed(3)})`;
}
const isClear = c => !c || /00$/i.test(c);
function imgUrl(file) {
  if (!file) return null;
  const base = String(file).split(/[\\/]/).pop().toLowerCase().replace(/\.(tga|png|bmp|dds)$/, "");
  if (base.startsWith("missing_texture")) return null;
  const map = { carriergui_radar: "radar_scope", carriergui_deck: "deck_overhead" };
  return "img/" + (map[base] || base) + ".png";
}
function stateCss(s, isBtn) {
  if (!s) return "";
  let css = "";
  if (s.bg && !isClear(s.bg)) css += `background-color:${rgba(s.bg)};`;
  if (isBtn && s.edge) css += `border-color:${isClear(s.edge) ? "transparent" : rgba(s.edge)};`;
  if (s.col) css += `color:${rgba(s.col)};`;
  if (s.size) css += `font-size:${s.size}px;`;
  if (s.font) css += `font-weight:${/Bold/i.test(s.font) ? 700 : 400};`;
  return css;
}
function addSkins(defs) {
  if (!defs) return;
  let css = "";
  for (const [id, d] of Object.entries(defs)) {
    SK[id] = d;
    css += `.${id}{${stateCss(d.n, false)}}`;
    css += `.btn.${id}{${stateCss(d.n, true)}}`;
    if (d.h) css += `.btn.${id}:hover{${stateCss(d.h, true)}}`;
    if (d.p) css += `.btn.${id}:active{${stateCss(d.p, true)}}`;
    if (d.x) css += `.btn.off.${id},.btn.off.${id}:hover{${stateCss(d.x, true)}}`;
  }
  skinCss.textContent += css;
}

// ------------------------------------------------------------------ widgets
function make(d) {
  let el;
  if (d.type === "EditBox") {
    el = document.createElement("input");
    el.type = d.password ? "password" : "text";
    el.spellcheck = false;
    el.addEventListener("input", () => query("edit", { name: d.name, text: el.value }));
    el.addEventListener("keydown", e => e.stopPropagation());
  } else {
    el = document.createElement("div");
    el.addEventListener("click", () => {
      if (d.type === "Button" && !d.en) return;
      if (d.type !== "Button" && !d.click) return;
      query("click", { name: d.name });
    });
  }
  if (d.wheel) {
    el.addEventListener("wheel", e => {
      e.preventDefault();
      if (e.deltaY) query("wheel", { name: d.name, delta: e.deltaY < 0 ? 1 : -1 });
    }, { passive: false });
  }
  el.addEventListener("mouseenter", e => { if (d.tip) showTip(d, e); });
  el.addEventListener("mousemove", e => { if (tipFor === d) placeTip(e); });
  el.addEventListener("mouseleave", () => { if (tipFor === d) hideTip(); });
  el.dataset.n = d.name;
  stage.appendChild(el);
  return el;
}

// ------------------------------------------------------------------ hover box
// A widget the hook gave hover text (setTooltipText) shows it in this box while the
// mouse is on it, e.g. a jet's details on the MARSHALL radar.  It updates live.
const tipBox = document.createElement("div");
tipBox.id = "tip"; tipBox.hidden = true;
document.body.appendChild(tipBox);
let tipFor = null;
function showTip(d, e) { tipFor = d; tipBox.textContent = d.tip; tipBox.hidden = false; placeTip(e); }
function hideTip() { tipFor = null; tipBox.hidden = true; }
function placeTip(e) {
  const r = tipBox.getBoundingClientRect();
  let x = e.clientX + 14, y = e.clientY + 16;
  if (x + r.width > innerWidth - 4) x = e.clientX - r.width - 10;
  if (y + r.height > innerHeight - 4) y = e.clientY - r.height - 10;
  tipBox.style.left = Math.max(4, x) + "px"; tipBox.style.top = Math.max(4, y) + "px";
}
function paint(name, d, what) {
  let w = W.get(name);
  if (!w) { w = { el: make(d), d }; W.set(name, w); what = null; }
  const el = w.el;
  const all = !what;
  if (all || what.b || what.v) {
    const shown = d.vis && d.x > -100 && d.w > 0 && d.h > 0;
    el.style.display = shown ? "" : "none";
    if (!shown && tipFor === d) hideTip();
    el.style.left = d.x + "px"; el.style.top = d.y + "px";
    el.style.width = d.w + "px"; el.style.height = d.h + "px";
    el.style.zIndex = d.z;
    el.style.transform = d.angle ? `rotate(${d.angle}deg)` : "";
  }
  if (all || what.s || what.e) {
    const s = SK[d.skin] || {};
    const n = s.n || {};
    const cls = [d.skin || ""];
    if (d.type === "Button") { cls.push("btn"); if (!d.en) cls.push("off"); }
    else if (d.type !== "EditBox") {
      if (d.click) cls.push("click");
      if (n.ha === "max") cls.push("ha-max");
      else if (n.ha === "middle") cls.push("ha-middle");
      if (s.wrap) cls.push("wrap");
    }
    const url = imgUrl(n.pic || n.file);
    if (url) { cls.push("pic"); el.style.backgroundImage = `url("${url}")`; }
    else el.style.backgroundImage = "";
    el.className = cls.join(" ");
    // a label lying over a button must not take its clicks
    el.style.pointerEvents = (d.type === "Button" || d.type === "EditBox" || d.click || d.wheel || d.tip) ? "" : "none";
    if (d.type !== "EditBox") el.style.lineHeight = n.size ? Math.round(n.size * 1.15) + "px" : "";
  }
  if (all || what.p) {
    el.classList.toggle("tip", !!d.tip);
    if (!d.tip && tipFor === d) hideTip();
    else if (tipFor === d) tipBox.textContent = d.tip;
    el.style.pointerEvents = (d.type === "Button" || d.type === "EditBox" || d.click || d.wheel || d.tip) ? "" : "none";
  }
  if (all || what.t) {
    if (d.type === "EditBox") { if (document.activeElement !== el) el.value = d.text; }
    else if (el.textContent !== d.text) el.textContent = d.text;
  }
}

// ------------------------------------------------------------------ messages
let lastSeq = -1;
function apply(m) {
  if (m.kind === "full") {
    stage.textContent = ""; W.clear(); skinCss.textContent = "";
    for (const k of Object.keys(SK)) delete SK[k];
    if (m.size) { SIZE = m.size; stage.style.width = SIZE[0] + "px"; stage.style.height = SIZE[1] + "px"; fit(); }
    if (m.title) document.title = m.title;
    addSkins(m.skins);
    for (const a of m.w) {
      const d = { name: a[0], type: a[1], x: a[2], y: a[3], w: a[4], h: a[5], z: a[6], vis: !!a[7], skin: a[8],
                  text: a[9], angle: a[10], en: !!a[11], password: !!a[12], wheel: !!a[13], click: !!a[14],
                  tip: a[15] || "" };
      paint(d.name, d, null);
    }
  } else if (m.kind === "diff") {
    addSkins(m.skins);
    for (const [name, c] of Object.entries(m.w || {})) {
      const w = W.get(name);
      if (!w) continue;
      const d = w.d;
      if (c.t !== undefined) d.text = c.t;
      if (c.b) [d.x, d.y, d.w, d.h, d.z, d.angle] = c.b;
      if (c.v !== undefined) d.vis = !!c.v;
      if (c.s !== undefined) d.skin = c.s;
      if (c.e !== undefined) d.en = !!c.e;
      if (c.p !== undefined) d.tip = c.p;
      paint(name, d, { t: c.t !== undefined, b: !!c.b, v: c.v !== undefined, s: c.s !== undefined, e: c.e !== undefined,
                       p: c.p !== undefined });
    }
  }
  lastSeq = m.seq;
}

// ------------------------------------------------------------------ fit to the window
function fit() {
  const s = Math.min(innerWidth / SIZE[0], innerHeight / SIZE[1]);
  stage.style.transform = `scale(${s})`;
  stage.style.left = Math.max(0, (innerWidth - SIZE[0] * s) / 2) + "px";
}
window.addEventListener("resize", fit);
fit();

// ------------------------------------------------------------------ move the window
// Press on any empty part of the panel and drag.  The window moves under the mouse, so
// the offset from where the press started is the whole move each time.
let drag = null, moveBusy = false;
stage.addEventListener("mousedown", e => {
  if (e.button === 0 && e.target === stage) drag = { x: e.clientX, y: e.clientY, moving: false };
});
window.addEventListener("mousemove", e => {
  if (!drag || moveBusy) return;
  const dx = e.clientX - drag.x, dy = e.clientY - drag.y;
  if (!drag.moving && Math.abs(dx) + Math.abs(dy) < 4) return;
  drag.moving = true;
  if (!dx && !dy) return;
  moveBusy = true;
  const done = () => { moveBusy = false; };
  if (!IN_DCS) return done();
  window.edQuery({ request: JSON.stringify({ method: "move", dx, dy }), persistent: false, onSuccess: done, onFailure: done });
});
window.addEventListener("mouseup", () => { drag = null; });

// ------------------------------------------------------------------ the panel hotkeys
window.addEventListener("keydown", e => {
  if (!e.ctrlKey || !e.shiftKey) return;
  const k = e.key.toLowerCase();
  if (k === "c" || k === "i" || k === "k") { e.preventDefault(); query("key", { combo: "ctrl+shift+" + k }); }
});

// ------------------------------------------------------------------ start
if (IN_DCS) {
  query("hello", { agent: navigator.userAgent, w: innerWidth, h: innerHeight, dpr: devicePixelRatio }, false, () => {
    query("ui", {}, true, apply);
  });
} else {
  const demo = (new URLSearchParams(location.search).get("demo") || "marshall").replace(/[^a-z0-9-]/g, "");
  fetch("demo-" + demo + ".json").then(r => r.json()).then(list => {
    (Array.isArray(list) ? list : [list]).forEach(apply);
    note.hidden = false; note.textContent = "preview outside DCS (demo-" + demo + ".json)";
  }).catch(() => { note.hidden = false; note.textContent = "open this page from DCS"; });
}
