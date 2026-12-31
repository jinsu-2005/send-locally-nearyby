(function () {
"use strict";

const $ = (id) => document.getElementById(id);
const el = (tag, cls, txt) => {
  const n = document.createElement(tag);
  if (cls) n.className = cls;
  if (txt != null) n.textContent = txt;
  return n;
};
const enc = encodeURIComponent;

const SESSION_KEY = "ls_web_session_v1";
const ENDED_MSG = "Session ended — enter PIN to reconnect";
const DL_MSG = "Download started — check your browser Downloads";

const st = {
  sid: null, tok: null, host: "Host", mode: "two_way",
  es: null, sseErr: 0, sseT: null, checking: false,
  feed: [], fileIds: new Set(), msgIds: new Set(), alertT: null,
};

const CAT_RULES = [
  [/^(jpe?g|png|webp|heic|heif|gif|bmp|svg|avif|ico|tiff?|raw|dng|cr2|nef|arw)$/, "img"],
  [/^(mp4|mkv|mov|webm|avi|m4v|3gp|wmv|flv|ts|mts)$/, "vid"],
  [/^(mp3|flac|wav|m4a|aac|ogg|opus|wma|aiff|alac|midi?)$/, "aud"],
  [/^(pdf|docx?|xlsx?|pptx?|od[tsp]|txt|md|markdown|csv|tsv|rtf|epub|mobi|json|xml|ya?ml|log|pages|numbers|key)$/, "doc"],
  [/^(zip|7z|tar|gz|tgz|bz2|xz|rar|zst|lz4|iso)$/, "arc"],
  [/^(apks?|aab|xapk|exe|msix?|dmg|pkg|deb|rpm|appimage|ipa|flatpak|snap)$/, "app"],
];
const CAT_SVG = {
  img: '<rect x="3" y="3" width="18" height="18" rx="3"/><circle cx="9" cy="9" r="1.7"/><path d="m21 15-4.5-4.5a2 2 0 0 0-2.8 0L6 18.2"/>',
  vid: '<rect x="2.5" y="4.5" width="19" height="15" rx="2.5"/><polygon points="10 9 15.5 12 10 15" fill="currentColor" stroke="none"/>',
  aud: '<path d="M9 18V5l12-2v13"/><circle cx="6" cy="18" r="3"/><circle cx="18" cy="16" r="3"/>',
  doc: '<path d="M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8Z"/><polyline points="14 2 14 8 20 8"/><line x1="8" y1="13" x2="16" y2="13"/><line x1="8" y1="17" x2="13" y2="17"/>',
  arc: '<rect x="3" y="4" width="18" height="5" rx="1.5"/><path d="M5 9v10a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V9"/><path d="M10 13h4"/>',
  app: '<path d="m12 3 8 4.5v9L12 21l-8-4.5v-9Z"/><path d="M12 12 20 7.5M12 12v9M12 12 4 7.5"/>',
  file: '<path d="M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8Z"/><polyline points="14 2 14 8 20 8"/>',
  txt: '<path d="M21 15a2 2 0 0 1-2 2H7l-4 4V5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2Z"/>',
  link: '<path d="M10 13a5 5 0 0 0 7.54.54l3-3a5 5 0 0 0-7.07-7.07l-1.72 1.71"/><path d="M14 11a5 5 0 0 0-7.54-.54l-3 3a5 5 0 0 0 7.07 7.07l1.71-1.71"/>',
};

function fileCat(name) {
  const b = String(name || "").split("/").pop(), d = b.lastIndexOf(".");
  if (d <= 0 || d === b.length - 1) return "file";
  const ext = b.slice(d + 1).toLowerCase();
  for (const [re, c] of CAT_RULES) if (re.test(ext)) return c;
  return "file";
}
function catBadge(c) {
  const s = el("span", "cat-badge cat-" + c);
  s.setAttribute("aria-hidden", "true");
  s.innerHTML = '<svg viewBox="0 0 24 24">' + (CAT_SVG[c] || CAT_SVG.file) + "</svg>";
  return s;
}

// Session persistence
function saveSess() {
  if (!st.sid || !st.tok) return;
  try { sessionStorage.setItem(SESSION_KEY, JSON.stringify({ sessionId: st.sid, token: st.tok, hostAlias: st.host, mode: st.mode })); } catch (_) {}
}
function loadSess() {
  try {
    const p = JSON.parse(sessionStorage.getItem(SESSION_KEY) || "null");
    return p && p.sessionId && p.token ? p : null;
  } catch (_) { return null; }
}
function clearSess() { try { sessionStorage.removeItem(SESSION_KEY); } catch (_) {} }

function sUrl(path, withTok) {
  const u = "/api/v1/sessions/" + enc(st.sid) + path;
  return withTok ? u + (u.includes("?") ? "&" : "?") + "token=" + enc(st.tok) : u;
}
function dlUrl(fid, explicit) {
  const base = explicit || sUrl("/files/" + enc(fid), false);
  return base + (base.includes("?") ? "&" : "?") + "token=" + enc(st.tok);
}
function authHdr(extra) {
  const h = Object.assign({}, extra || {});
  if (st.tok) h.Authorization = "Bearer " + st.tok;
  return h;
}
function setHost(a) {
  if (!a) return;
  st.host = a;
  $("host-sub").textContent = "Connected to " + a;
  $("target-host-name").textContent = a;
  $("empty-host-name").textContent = a;
}

// Theme
function applyTheme(t) {
  document.documentElement.dataset.theme = t;
  $("icon-sun").classList.toggle("hidden", t !== "dark");
  $("icon-moon").classList.toggle("hidden", t === "dark");
  const m = $("meta-theme-color");
  if (m) m.setAttribute("content", t === "dark" ? "#070b14" : "#f2f6fc");
}
function initTheme() {
  let saved = "dark";
  try { saved = localStorage.getItem("ls_theme") || "dark"; } catch (_) {}
  applyTheme(saved);
  $("theme-btn").addEventListener("click", () => {
    const next = document.documentElement.dataset.theme === "dark" ? "light" : "dark";
    applyTheme(next);
    try { localStorage.setItem("ls_theme", next); } catch (_) {}
  });
}

function playChime() {
  try {
    const Ctx = window.AudioContext || window.webkitAudioContext;
    if (!Ctx) return;
    const ctx = new Ctx(), now = ctx.currentTime, o = ctx.createOscillator(), g = ctx.createGain();
    o.type = "sine";
    o.frequency.setValueAtTime(660, now);
    o.frequency.exponentialRampToValueAtTime(990, now + 0.14);
    g.gain.setValueAtTime(0.06, now);
    g.gain.exponentialRampToValueAtTime(0.001, now + 0.24);
    o.connect(g); g.connect(ctx.destination);
    o.start(now); o.stop(now + 0.25);
    setTimeout(() => { try { ctx.close(); } catch (_) {} }, 400);
  } catch (_) {}
}

function fmtBytes(n) {
  if (!n || n <= 0) return "0 B";
  const u = ["B", "KB", "MB", "GB", "TB"], i = Math.min(Math.floor(Math.log(n) / Math.log(1024)), 4), v = n / Math.pow(1024, i);
  return (i === 0 ? v.toFixed(0) : v.toFixed(v >= 100 ? 0 : 1)) + " " + u[i];
}
function fmtSpeed(bps) {
  if (!bps || bps <= 0) return "0 MB/s";
  const mb = bps / 1048576;
  return mb >= 1 ? mb.toFixed(mb >= 100 ? 0 : 1) + " MB/s" : (bps / 1024).toFixed(0) + " KB/s";
}
function fmtEta(s) {
  if (!Number.isFinite(s) || s < 0) return "";
  return s < 60 ? Math.ceil(s) + "s" : Math.floor(s / 60) + "m " + Math.ceil(s % 60) + "s";
}

let toastT = null;
function toast(msg, kind) {
  const t = $("toast");
  $("toast-text").textContent = msg;
  t.className = "toast" + (kind === "ok" ? " ok" : kind === "err" ? " err" : "");
  clearTimeout(toastT);
  toastT = setTimeout(() => t.classList.add("hidden"), 2800);
}
function pinMsg(msg, calm) {
  const e = $("pin-error");
  e.textContent = msg || "";
  e.className = msg ? ("pin-msg" + (calm ? " calm" : "")) : "pin-msg hidden";
}
function safeErr(msg, fb) {
  return !msg || /invalid session token|missing session token/i.test(msg) ? (fb || ENDED_MSG) : msg;
}

function showAlert({ title, sub, url, dlName, copy }) {
  const box = $("incoming-alert"), dl = $("incoming-alert-dl"), cp = $("incoming-alert-copy");
  $("incoming-alert-title").textContent = title;
  $("incoming-alert-sub").textContent = sub || "";
  if (url) {
    dl.href = url;
    dl.setAttribute("download", dlName || "file");
    dl.setAttribute("target", "ls-dl-frame");
    dl.classList.remove("hidden");
  } else dl.classList.add("hidden");
  if (copy) { cp.onclick = () => copyText(copy); cp.classList.remove("hidden"); } else cp.classList.add("hidden");
  box.classList.remove("hidden");
  playChime();
  clearTimeout(st.alertT);
  st.alertT = setTimeout(() => box.classList.add("hidden"), 12000);
}

async function copyText(text) {
  if (navigator.clipboard && window.isSecureContext) {
    try { await navigator.clipboard.writeText(text); toast("Copied to clipboard", "ok"); return; } catch (_) {}
  }
  const ta = el("textarea");
  ta.value = text; ta.setAttribute("readonly", ""); ta.style.cssText = "position:fixed;left:-9999px";
  document.body.appendChild(ta); ta.select();
  try { document.execCommand("copy"); toast("Copied to clipboard", "ok"); } catch (_) { toast("Copy failed", "err"); }
  document.body.removeChild(ta);
}

function detectBrowser() {
  const ua = navigator.userAgent;
  for (const [r, n] of [[/iPhone/i,"iPhone"],[/iPad/i,"iPad"],[/Android/i,"Android"],[/Windows/i,"Windows"],[/Mac/i,"Mac"],[/Linux/i,"Linux"]])
    if (r.test(ua)) return n + " Browser";
  return "Web Browser";
}

// Bootstrap / Resume / Auth
async function init() {
  initTheme();
  initUploads();

  $("toast").addEventListener("click", () => $("toast").classList.add("hidden"));
  $("incoming-alert-close").addEventListener("click", () => $("incoming-alert").classList.add("hidden"));
  $("incoming-alert-dl").addEventListener("click", () => toast(DL_MSG, "ok"));
  $("download-all-btn").addEventListener("click", () => toast(DL_MSG, "ok"));

  $("dl-frame").addEventListener("load", () => {
    if (!st.sid) return;
    try {
      const d = $("dl-frame").contentDocument;
      const txt = (d && d.body && d.body.textContent) || "";
      if (/invalid session|missing session|session not found/i.test(txt)) expireSession();
    } catch (_) {}
  });

  const closeHelp = () => $("help-modal").classList.add("hidden");
  $("help-btn").addEventListener("click", () => $("help-modal").classList.remove("hidden"));
  $("help-close").addEventListener("click", closeHelp);
  $("help-modal").addEventListener("click", (e) => { if (e.target === $("help-modal")) closeHelp(); });
  document.addEventListener("keydown", (e) => { if (e.key === "Escape") closeHelp(); });
  $("leave-btn").addEventListener("click", disconnect);
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "visible" && st.sid && (!st.es || st.es.readyState !== EventSource.OPEN)) checkAlive();
  });

  $("pin-sub").textContent = location.host;
  let requirePin = true;
  try {
    const res = await fetch("/api/v1/web/status");
    if (res.ok) {
      const info = await res.json();
      if (info.app_name) {
        $("app-title").textContent = info.app_name;
        document.title = info.app_name + " · Web Share";
        $("download-all-btn").setAttribute("download", info.app_name + "-files.zip");
      }
      st.host = info.host_alias || "Host";
      $("pin-host-name").textContent = st.host;
      requirePin = info.require_pin !== false;
      if (!requirePin) { $("pin-input").required = false; $("pin-input").classList.add("hidden"); }
    }
  } catch (_) {}

  $("pin-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    await auth($("pin-input").value.trim(), $("guest-name-input").value.trim() || detectBrowser(), false);
  });

  const urlPin = new URLSearchParams(location.search).get("pin");
  if (urlPin) {
    if (history.replaceState) { try { history.replaceState(null, "", location.pathname); } catch (_) {} }
    clearSess();
    $("pin-input").value = urlPin;
    await auth(urlPin, detectBrowser(), true);
    return;
  }

  const saved = loadSess();
  if (saved) { await tryResume(saved); return; }
  if (!requirePin) await auth("", detectBrowser(), true);
}

async function tryResume(saved) {
  try {
    const res = await fetch("/api/v1/sessions/" + enc(saved.sessionId) + "/resume?token=" + enc(saved.token), {
      headers: { Authorization: "Bearer " + saved.token },
    });
    if (!res.ok) { clearSess(); pinMsg(ENDED_MSG, true); return false; }
    const d = await res.json();
    st.sid = d.session_id || saved.sessionId;
    st.tok = d.session_token || saved.token;
    st.host = d.host_alias || saved.hostAlias || st.host;
    st.mode = d.mode || saved.mode || "two_way";
    saveSess();
    enterWorkspace(d.shared_files || [], d.messages || []);
    return true;
  } catch (_) {
    clearSess(); pinMsg(ENDED_MSG, true); return false;
  }
}

async function auth(pin, alias, silent) {
  pinMsg("");
  const btn = $("pin-submit");
  btn.disabled = true;
  try {
    const res = await fetch("/api/v1/web/auth", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ pin, guest_alias: alias }),
    });
    if (res.status === 429) {
      const b = await res.json().catch(() => ({}));
      throw new Error(b.error || "Too many attempts. Wait 60s.");
    }
    if (!res.ok) {
      const b = await res.json().catch(() => ({}));
      throw new Error(safeErr(b.error, "Invalid PIN"));
    }
    const d = await res.json();
    st.sid = d.session_id; st.tok = d.session_token;
    st.host = d.host_alias || st.host; st.mode = d.mode || "two_way";
    saveSess();
    if (location.search.includes("pin=") && history.replaceState) { try { history.replaceState(null, "", location.pathname); } catch (_) {} }
    enterWorkspace(d.shared_files || [], d.messages || []);
  } catch (err) {
    if (!silent || err.message) pinMsg(safeErr(err.message, "Connection failed"), false);
  } finally { btn.disabled = false; }
}

function resetPin(msg, calm, toastText) {
  clearTimeout(st.sseT); st.sseT = null; st.checking = false; st.sseErr = 0;
  if (st.es) { st.es.close(); st.es = null; }
  st.feed.forEach((it) => { if (it.xhr) { it.xhr.onabort = null; try { it.xhr.abort(); } catch (_) {} it.xhr = null; } });
  clearSess();
  st.sid = null; st.tok = null; st.feed = []; st.fileIds.clear(); st.msgIds.clear();
  ["workspace-view", "conn-pill", "leave-btn", "host-sub", "incoming-alert"].forEach((id) => $(id).classList.add("hidden"));
  $("pin-input").value = "";
  $("pin-view").classList.remove("hidden");
  pinMsg(msg, calm);
  if (toastText) toast(toastText);
}

function expireSession(toastText) {
  if (!st.sid && $("workspace-view").classList.contains("hidden")) { clearSess(); pinMsg(ENDED_MSG, true); return; }
  resetPin(ENDED_MSG, true, toastText);
}

async function disconnect() {
  const sid = st.sid, tok = st.tok;
  resetPin("", false, "Disconnected");
  if (sid && tok) {
    try { await fetch("/api/v1/sessions/" + enc(sid) + "?token=" + enc(tok), { method: "DELETE", headers: { Authorization: "Bearer " + tok } }); } catch (_) {}
  }
}

function enterWorkspace(files, msgs) {
  pinMsg("");
  $("pin-view").classList.add("hidden");
  $("workspace-view").classList.remove("hidden");
  setHost(st.host);
  $("host-sub").classList.remove("hidden");
  $("conn-pill").classList.remove("hidden", "warn");
  $("conn-text").textContent = "Connected";
  $("leave-btn").classList.remove("hidden");
  st.feed = []; st.fileIds.clear(); st.msgIds.clear();
  mergeSnap(files, msgs);
  applyMode(st.mode);
  renderFeed();
  connectSse();
}

function mergeSnap(files, msgs) {
  const now = Date.now();
  (files || []).forEach((f, idx) => {
    if (!f || !f.file_id || st.fileIds.has(f.file_id)) return;
    st.fileIds.add(f.file_id);
    st.feed.push({ id: "in_" + f.file_id, fileId: f.file_id, kind: "file_in", name: f.relative_path || f.name, rawName: f.name, size: f.size_bytes, sender: st.host, url: dlUrl(f.file_id, f.download_url), ts: now - idx, fresh: false });
  });
  (msgs || []).forEach((m) => {
    if (!m || !m.message_id || st.msgIds.has(m.message_id)) return;
    st.msgIds.add(m.message_id);
    const self = m.direction === "incoming" && m.session_id === st.sid;
    st.feed.push({ id: "m_" + m.message_id, kind: self ? "text_out" : "text_in", content: m.content, isUrl: Boolean(m.is_url), sender: self ? "You" : (m.sender_alias || st.host), ts: m.created_at_ms || now, fresh: false });
  });
  st.feed.sort((a, b) => (b.ts || 0) - (a.ts || 0));
}

function applyMode(m) {
  st.mode = m || "two_way";
  $("composer-card").classList.toggle("hidden", st.mode === "download_only");
}

// SSE & Session Health Check
async function checkAlive() {
  if (!st.sid || !st.tok || st.checking) return;
  st.checking = true;
  try {
    const res = await fetch(sUrl("/resume", true), { headers: authHdr() });
    if (res.status === 401 || res.status === 404) { expireSession(); return; }
    if (res.ok) {
      const d = await res.json().catch(() => null);
      if (d) {
        if (d.host_alias) setHost(d.host_alias);
        if (d.mode) applyMode(d.mode);
        mergeSnap(d.shared_files, d.messages);
        saveSess(); renderFeed();
      }
      if (!st.es || st.es.readyState === EventSource.CLOSED) connectSse();
    }
  } catch (_) {} finally { st.checking = false; }
}

function connectSse() {
  if (st.es) st.es.close();
  if (!st.sid || !st.tok) return;
  const es = new EventSource(sUrl("/events", true));
  st.es = es;

  es.onopen = () => {
    if (st.es !== es) return;
    st.sseErr = 0; clearTimeout(st.sseT); st.sseT = null;
    $("conn-pill").classList.remove("warn");
    $("conn-text").textContent = "Connected";
  };
  es.onerror = () => {
    if (st.es !== es || !st.sid) return;
    st.sseErr += 1;
    $("conn-pill").classList.add("warn");
    $("conn-text").textContent = "Reconnecting";
    if (!st.sseT) {
      st.sseT = setTimeout(() => {
        st.sseT = null;
        if (st.es === es && es.readyState !== EventSource.OPEN) checkAlive();
      }, st.sseErr >= 2 ? 1200 : 2400);
    }
  };
  es.onmessage = (evt) => {
    if (!evt.data || st.es !== es) return;
    let msg;
    try { msg = JSON.parse(evt.data); } catch (_) { return; }

    switch (msg.type) {
      case "session_ready":
        if (msg.host_alias) setHost(msg.host_alias);
        if (msg.mode) applyMode(msg.mode);
        saveSess();
        break;
      case "item_offered": {
        const f = msg.item; if (!f) break;
        const url = dlUrl(f.file_id, msg.download_url), name = f.relative_path || f.name, sender = msg.sender_alias || st.host;
        st.feed = st.feed.filter((x) => !(x.kind === "file_in" && x.fileId === f.file_id));
        st.fileIds.add(f.file_id);
        const entry = { id: "in_" + f.file_id, fileId: f.file_id, kind: "file_in", name, rawName: f.name, size: f.size_bytes, sender, url, ts: Date.now(), fresh: true };
        st.feed.unshift(entry); renderFeed();
        showAlert({ title: sender + " sent " + name, sub: fmtBytes(f.size_bytes) + " · Click Download to save", url, dlName: f.name });
        setTimeout(() => { entry.fresh = false; renderFeed(); }, 9000);
        break;
      }
      case "item_removed":
        if (!msg.file_id) break;
        st.fileIds.delete(msg.file_id);
        st.feed = st.feed.filter((x) => !(x.kind === "file_in" && x.fileId === msg.file_id));
        renderFeed();
        break;
      case "text_received": {
        const m = msg.message; if (!m || st.msgIds.has(m.message_id)) break;
        st.msgIds.add(m.message_id);
        const sender = m.sender_alias || st.host;
        const entry = { id: "m_" + m.message_id, kind: "text_in", content: m.content, isUrl: Boolean(m.is_url), sender, ts: m.created_at_ms || Date.now(), fresh: true };
        st.feed.unshift(entry); renderFeed();
        showAlert({ title: "Message from " + sender, sub: m.content, copy: m.content });
        setTimeout(() => { entry.fresh = false; renderFeed(); }, 9000);
        break;
      }
      case "transfer_cancelled": {
        let hit = null;
        st.feed.forEach((it) => {
          if (it.kind !== "file_out") return;
          const ok = (msg.file_id && it.fileId === msg.file_id) || (msg.transfer_id && msg.transfer_id.endsWith("_" + it.fileId));
          if (ok && (it.status === "active" || it.status === "queued")) {
            it.status = "cancelled"; it.error = msg.reason || "Cancelled";
            if (it.xhr) { try { it.xhr.abort(); } catch (_) {} it.xhr = null; }
            hit = it;
          }
        });
        renderFeed();
        const lbl = msg.file_name || (hit && hit.name);
        toast(lbl ? "Transfer cancelled: " + lbl : "Transfer cancelled");
        break;
      }
      case "mode_changed": applyMode(msg.mode); saveSess(); break;
      case "session_closed": expireSession("Session ended by host"); break;
    }
  };
}

// Uploads
function initUploads() {
  const fi = $("file-input"), foi = $("folder-input");
  if (!("webkitdirectory" in foi)) $("pick-folder-btn").classList.add("hidden");
  $("pick-files-btn").addEventListener("click", () => fi.click());
  $("pick-folder-btn").addEventListener("click", () => foi.click());
  fi.addEventListener("change", () => { if (fi.files.length) enqueue(Array.from(fi.files)); fi.value = ""; });
  foi.addEventListener("change", () => { if (foi.files.length) enqueue(Array.from(foi.files)); foi.value = ""; });

  const dz = $("dropzone");
  ["dragenter", "dragover"].forEach((ev) => dz.addEventListener(ev, (e) => { e.preventDefault(); dz.classList.add("drag-over"); }));
  ["dragleave", "drop"].forEach((ev) => dz.addEventListener(ev, (e) => { e.preventDefault(); dz.classList.remove("drag-over"); }));
  dz.addEventListener("drop", async (e) => {
    const items = e.dataTransfer && e.dataTransfer.items;
    if (items && items.length && items[0].webkitGetAsEntry) {
      const out = [];
      for (const it of Array.from(items)) { const ent = it.webkitGetAsEntry(); if (ent) await walk(ent, "", out); }
      if (out.length) enqueue(out);
    } else if (e.dataTransfer && e.dataTransfer.files.length) enqueue(Array.from(e.dataTransfer.files));
  });

  $("text-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    const inp = $("text-input"), content = inp.value.trim();
    if (!content || !st.sid) return;
    inp.value = "";
    try {
      const res = await fetch(sUrl("/messages", false), {
        method: "POST",
        headers: authHdr({ "Content-Type": "application/json" }),
        body: JSON.stringify({ content }),
      });
      if (res.status === 401) { expireSession(); return; }
      if (!res.ok) throw new Error();
      const sent = await res.json().catch(() => null);
      const mid = (sent && sent.message_id) || ("loc_" + Date.now());
      st.msgIds.add(mid);
      st.feed.unshift({ id: "m_" + mid, kind: "text_out", content, isUrl: /^https?:\/\//i.test(content), sender: "You", ts: Date.now(), fresh: false });
      renderFeed(); toast("Message sent", "ok");
    } catch (_) { toast("Failed to send message", "err"); }
  });
}

function walk(ent, pfx, out) {
  return new Promise((res) => {
    if (ent.isFile) ent.file((file) => { out.push({ file, rel: pfx ? pfx + "/" + file.name : null }); res(); }, res);
    else if (ent.isDirectory) {
      const r = ent.createReader(), next = pfx ? pfx + "/" + ent.name : ent.name;
      const more = () => r.readEntries(async (list) => { if (!list.length) return res(); for (const c of list) await walk(c, next, out); more(); }, res);
      more();
    } else res();
  });
}

async function enqueue(raw) {
  if (!st.sid) return;
  const norm = raw.map((it) => it.file ? it : { file: it, rel: it.webkitRelativePath && it.webkitRelativePath.includes("/") ? it.webkitRelativePath : null });
  const offers = norm.map((x, i) => ({
    file_id: "w_" + Date.now().toString(36) + "_" + i + "_" + Math.random().toString(36).slice(2, 6),
    name: x.file.name, relative_path: x.rel, size_bytes: x.file.size, mime_type: x.file.type || null,
  }));

  const decs = new Map();
  try {
    const prep = await fetch(sUrl("/offers", false), {
      method: "POST", headers: authHdr({ "Content-Type": "application/json" }), body: JSON.stringify({ items: offers }),
    });
    if (prep.status === 401) { expireSession(); return; }
    if (!prep.ok) { const err = await prep.json().catch(() => ({})); toast(safeErr(err.error, "Host rejected transfer"), "err"); return; }
    ((await prep.json()).decisions || []).forEach((d) => decs.set(d.file_id, d));
  } catch (_) { toast("Network error", "err"); return; }

  const jobs = [];
  norm.forEach((ent, i) => {
    const m = offers[i], d = decs.get(m.file_id);
    const j = {
      id: "out_" + m.file_id, kind: "file_out", fileId: m.file_id, file: ent.file,
      name: m.relative_path || m.name, size: m.size_bytes, offset: d ? d.resume_offset : 0,
      status: d && !d.accepted ? "failed" : "queued", error: d && !d.accepted ? (d.reject_reason || "Rejected") : null,
      loaded: 0, speed: 0, eta: null, xhr: null, ts: Date.now() + i,
    };
    st.feed.unshift(j);
    if (j.status === "queued") jobs.push(j);
  });
  renderFeed();
  await pool(jobs.filter((j) => j.size < 8388608), 3, uploadFile);
  await pool(jobs.filter((j) => j.size >= 8388608), 1, uploadFile);
}

async function pool(items, lim, fn) {
  let i = 0;
  await Promise.all(Array.from({ length: Math.min(lim, items.length) }, async () => { while (i < items.length && st.sid) await fn(items[i++]); }));
}

function uploadFile(job) {
  return new Promise((res) => {
    if (job.status === "cancelled" || !st.sid) return res();
    job.status = "active";
    const xhr = new XMLHttpRequest();
    job.xhr = xhr;
    xhr.open("PUT", sUrl("/files/" + enc(job.fileId), false), true);
    if (st.tok) xhr.setRequestHeader("Authorization", "Bearer " + st.tok);
    xhr.setRequestHeader("X-Offset", String(job.offset || 0));
    xhr.setRequestHeader("X-File-Name", enc(job.file.name));

    const t0 = performance.now();
    let lastDraw = 0;
    xhr.upload.onprogress = (ev) => {
      if (!ev.lengthComputable) return;
      job.loaded = job.offset + ev.loaded;
      const sec = (performance.now() - t0) / 1000;
      if (sec > 0.15) { job.speed = ev.loaded / sec; job.eta = job.speed > 0 ? (job.size - job.loaded) / job.speed : null; }
      const now = performance.now();
      if (now - lastDraw > 120) { lastDraw = now; renderFeed(); }
    };
    xhr.onload = () => {
      job.xhr = null;
      if (xhr.status === 401) { expireSession(); return res(); }
      if (xhr.status >= 200 && xhr.status < 300) {
        job.status = "completed"; job.loaded = job.size; job.eta = 0;
        toast("Sent " + job.file.name, "ok");
      } else { job.status = "failed"; job.error = "Transfer failed (" + xhr.status + ")"; }
      renderFeed(); res();
    };
    xhr.onerror = () => { job.xhr = null; job.status = "failed"; job.error = "Connection lost"; renderFeed(); res(); };
    xhr.onabort = () => { job.xhr = null; job.status = "cancelled"; renderFeed(); res(); };
    xhr.send(job.offset > 0 ? job.file.slice(job.offset) : job.file);
    renderFeed();
  });
}

// Feed Renderer
function renderFeed() {
  const list = $("feed-list"), items = st.feed;
  $("feed-count").textContent = String(items.length);
  $("feed-empty").classList.toggle("hidden", items.length > 0);

  const dlAll = $("download-all-btn");
  if (items.filter((x) => x.kind === "file_in").length >= 2 && st.sid) {
    dlAll.href = sUrl("/archive.zip", true);
    dlAll.setAttribute("target", "ls-dl-frame");
    dlAll.classList.remove("hidden");
  } else dlAll.classList.add("hidden");

  list.innerHTML = "";
  items.slice(0, 120).forEach((it) => {
    const isIn = it.kind === "file_in" || it.kind === "text_in";
    const row = el("div", "feed-item " + (isIn ? "incoming" : "outgoing") + (it.fresh ? " fresh" : ""));
    const top = el("div", "item-top"), lead = el("div", "item-lead"), main = el("div", "item-main"), act = el("div", "item-actions");
    const isFile = it.kind === "file_in" || it.kind === "file_out";
    lead.appendChild(catBadge(isFile ? fileCat(it.rawName || it.name) : (it.isUrl ? "link" : "txt")));

    const kicker = el("div", "item-kicker " + (isIn ? "in" : "out"), isIn ? ("↓ From " + (it.sender || st.host)) : (it.kind === "file_out" ? "↑ Sent by You" : "↑ You · Sent"));
    if (it.fresh) kicker.appendChild(el("span", "new-tag", "NEW"));
    main.appendChild(kicker);

    if (it.kind === "file_in") {
      main.append(el("div", "item-name", it.name), el("div", "item-meta mono", fmtBytes(it.size)));
      const dl = el("a", "btn emerald sm", "Download");
      dl.href = it.url; dl.setAttribute("download", it.rawName || it.name); dl.setAttribute("target", "ls-dl-frame");
      dl.addEventListener("click", () => toast(DL_MSG, "ok"));
      act.appendChild(dl);
      lead.appendChild(main); top.append(lead, act); row.appendChild(top);
    } else if (it.kind === "file_out") {
      const pct = it.size > 0 ? Math.min(100, Math.round((it.loaded / it.size) * 100)) : it.status === "completed" ? 100 : 0;
      const meta = it.status === "active"
        ? fmtBytes(it.loaded) + " / " + fmtBytes(it.size) + " · " + fmtSpeed(it.speed) + (it.eta ? " · " + fmtEta(it.eta) : "")
        : it.status === "completed" ? fmtBytes(it.size) + " · ✓ Sent"
        : it.status === "failed" ? (it.error || "Failed")
        : it.status === "cancelled" ? "Cancelled" : fmtBytes(it.size) + " · Queued";
      main.append(el("div", "item-name", it.name), el("div", "item-meta mono", meta));
      if (it.status === "active" || it.status === "queued") {
        const c = el("button", "btn danger sm", "Cancel"); c.type = "button";
        c.addEventListener("click", () => { it.status = "cancelled"; if (it.xhr) it.xhr.abort(); renderFeed(); });
        act.appendChild(c);
      }
      lead.appendChild(main); top.appendChild(lead);
      if (act.childNodes.length) top.appendChild(act);
      row.appendChild(top);
      const track = el("div", "progress-track"), fill = el("div", "progress-fill" + (it.status === "completed" ? " done" : it.status === "failed" ? " err" : ""));
      fill.style.width = pct + "%"; track.appendChild(fill); row.appendChild(track);
    } else {
      main.appendChild(el("div", "item-text-body", it.content));
      const cp = el("button", "btn secondary sm", "Copy"); cp.type = "button";
      cp.addEventListener("click", () => copyText(it.content));
      act.appendChild(cp);
      if (it.isUrl && /^https?:\/\//i.test(it.content.trim())) {
        const op = el("a", "btn primary sm", "Open");
        op.href = it.content.trim(); op.target = "_blank"; op.rel = "noopener noreferrer";
        act.appendChild(op);
      }
      lead.appendChild(main); top.append(lead, act); row.appendChild(top);
    }
    list.appendChild(row);
  });
}

init();
})();
