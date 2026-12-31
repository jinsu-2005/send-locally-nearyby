(function () {
  "use strict";

  const $ = (id) => document.getElementById(id);

  const state = {
    sessionId: null,
    token: null,
    hostAlias: "Host",
    mode: "two_way",
    events: null,
    // Unified chronological feed items:
    // { id, kind: 'file_in' | 'file_out' | 'text_in' | 'text_out', ts, fresh, ... }
    feed: [],
    receivedFileIds: new Set(),
    seenMessageIds: new Set(),
    alertTimer: null,
  };

  // --- Theme ---
  function initTheme() {
    const saved = localStorage.getItem("ls_theme") || "dark";
    applyTheme(saved);
    $("theme-btn").addEventListener("click", () => {
      const next = document.documentElement.dataset.theme === "dark" ? "light" : "dark";
      applyTheme(next);
      localStorage.setItem("ls_theme", next);
    });
  }

  function applyTheme(theme) {
    document.documentElement.dataset.theme = theme;
    $("icon-sun").classList.toggle("hidden", theme !== "dark");
    $("icon-moon").classList.toggle("hidden", theme === "dark");
  }

  // --- Gentle Zero-Asset Web Audio Chime on Incoming Host Item ---
  function playChime() {
    try {
      const Ctx = window.AudioContext || window.webkitAudioContext;
      if (!Ctx) return;
      const ctx = new Ctx();
      const now = ctx.currentTime;
      const osc = ctx.createOscillator();
      const gain = ctx.createGain();
      osc.type = "sine";
      osc.frequency.setValueAtTime(660, now);
      osc.frequency.exponentialRampToValueAtTime(990, now + 0.14);
      gain.gain.setValueAtTime(0.06, now);
      gain.gain.exponentialRampToValueAtTime(0.001, now + 0.24);
      osc.connect(gain);
      gain.connect(ctx.destination);
      osc.start(now);
      osc.stop(now + 0.25);
      setTimeout(() => { try { ctx.close(); } catch (_) {} }, 400);
    } catch (_) {}
  }

  // --- Helpers ---
  function formatBytes(n) {
    if (!n || n <= 0) return "0 B";
    const units = ["B", "KB", "MB", "GB", "TB"];
    const i = Math.min(Math.floor(Math.log(n) / Math.log(1024)), units.length - 1);
    const val = n / Math.pow(1024, i);
    return (i === 0 ? val.toFixed(0) : val.toFixed(val >= 100 ? 0 : 1)) + " " + units[i];
  }

  function formatSpeed(bps) {
    if (!bps || bps <= 0) return "0 MB/s";
    const mb = bps / (1024 * 1024);
    return mb >= 1 ? mb.toFixed(mb >= 100 ? 0 : 1) + " MB/s" : (bps / 1024).toFixed(0) + " KB/s";
  }

  function formatEta(secs) {
    if (!Number.isFinite(secs) || secs < 0) return "";
    if (secs < 60) return Math.ceil(secs) + "s";
    const m = Math.floor(secs / 60);
    const s = Math.ceil(secs % 60);
    return m + "m " + s + "s";
  }

  let toastTimer = null;
  function showToast(msg) {
    const el = $("toast");
    el.textContent = msg;
    el.classList.remove("hidden");
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => el.classList.add("hidden"), 2500);
  }

  function showIncomingAlert({ title, subtitle, downloadUrl, downloadName, copyContent }) {
    const box = $("incoming-alert");
    $("incoming-alert-title").textContent = title;
    $("incoming-alert-sub").textContent = subtitle || "";

    const dlBtn = $("incoming-alert-dl");
    const copyBtn = $("incoming-alert-copy");
    if (downloadUrl) {
      dlBtn.href = downloadUrl;
      dlBtn.setAttribute("download", downloadName || "file");
      dlBtn.classList.remove("hidden");
    } else {
      dlBtn.classList.add("hidden");
    }
    if (copyContent) {
      copyBtn.onclick = () => copyText(copyContent);
      copyBtn.classList.remove("hidden");
    } else {
      copyBtn.classList.add("hidden");
    }

    box.classList.remove("hidden");
    playChime();
    clearTimeout(state.alertTimer);
    state.alertTimer = setTimeout(() => box.classList.add("hidden"), 12000);
  }

  // Plain-HTTP safe clipboard copy (falls back when navigator.clipboard is unavailable)
  async function copyText(text) {
    if (navigator.clipboard && window.isSecureContext) {
      try {
        await navigator.clipboard.writeText(text);
        showToast("Copied to clipboard");
        return;
      } catch (_) {}
    }
    const ta = document.createElement("textarea");
    ta.value = text;
    ta.setAttribute("readonly", "");
    ta.style.position = "fixed";
    ta.style.left = "-9999px";
    document.body.appendChild(ta);
    ta.select();
    try {
      document.execCommand("copy");
      showToast("Copied to clipboard");
    } catch (_) {
      showToast("Copy failed");
    }
    document.body.removeChild(ta);
  }

  function authHeaders(extra) {
    const h = Object.assign({}, extra || {});
    if (state.token) h["Authorization"] = "Bearer " + state.token;
    return h;
  }

  function detectBrowserName() {
    const ua = navigator.userAgent;
    if (/iPhone/i.test(ua)) return "iPhone Browser";
    if (/iPad/i.test(ua)) return "iPad Browser";
    if (/Android/i.test(ua)) return "Android Browser";
    if (/Windows/i.test(ua)) return "Windows Browser";
    if (/Mac/i.test(ua)) return "Mac Browser";
    if (/Linux/i.test(ua)) return "Linux Browser";
    return "Web Browser";
  }

  function buildDownloadUrl(fileId, explicitUrl) {
    const base = explicitUrl || ("/api/v1/sessions/" + encodeURIComponent(state.sessionId) + "/files/" + encodeURIComponent(fileId));
    return base + (base.includes("?") ? "&" : "?") + "token=" + encodeURIComponent(state.token);
  }

  // --- Bootstrap / Auto-Connect ---
  async function init() {
    initTheme();
    initUploadControls();

    $("incoming-alert-close").addEventListener("click", () => {
      $("incoming-alert").classList.add("hidden");
    });

    $("help-btn").addEventListener("click", () => {
      $("help-modal").classList.remove("hidden");
    });
    $("help-close").addEventListener("click", () => {
      $("help-modal").classList.add("hidden");
    });
    $("help-modal").addEventListener("click", (e) => {
      if (e.target === $("help-modal")) $("help-modal").classList.add("hidden");
    });

    $("leave-btn").addEventListener("click", disconnectAndReset);
    window.addEventListener("pagehide", notifyLeaveBeacon);
    window.addEventListener("beforeunload", notifyLeaveBeacon);

    let requirePin = true;
    try {
      const res = await fetch("/api/v1/web/status");
      if (res.ok) {
        const info = await res.json();
        if (info.app_name) {
          $("app-title").textContent = info.app_name;
          document.title = info.app_name + " · Web Share";
        }
        state.hostAlias = info.host_alias || "Host";
        $("pin-host-name").textContent = state.hostAlias;
        $("pin-sub").textContent = location.host;
        requirePin = info.require_pin !== false;
        if (!requirePin) {
          $("pin-input").required = false;
          $("pin-input").classList.add("hidden");
        }
      }
    } catch (_) {}

    $("pin-form").addEventListener("submit", onPinSubmit);

    // Seamless QR Scan Auto-Connect: if ?pin=xxxx is present (or PIN not required), connect right away!
    const params = new URLSearchParams(location.search);
    const urlPin = params.get("pin");
    if (urlPin) {
      $("pin-input").value = urlPin;
      attemptAuth(urlPin, detectBrowserName(), true);
    } else if (!requirePin) {
      attemptAuth("", detectBrowserName(), true);
    }
  }

  async function onPinSubmit(e) {
    e.preventDefault();
    const pin = $("pin-input").value.trim();
    const guestName = $("guest-name-input").value.trim() || detectBrowserName();
    await attemptAuth(pin, guestName, false);
  }

  async function attemptAuth(pin, guestName, silentAuto) {
    const errEl = $("pin-error");
    errEl.classList.add("hidden");
    const btn = $("pin-submit");
    btn.disabled = true;

    try {
      const res = await fetch("/api/v1/web/auth", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ pin, guest_alias: guestName }),
      });

      if (res.status === 429) {
        const body = await res.json().catch(() => ({}));
        throw new Error(body.error || "Too many attempts. Wait 60s.");
      }
      if (!res.ok) {
        const body = await res.json().catch(() => ({}));
        throw new Error(body.error || "Invalid PIN");
      }

      const data = await res.json();
      state.sessionId = data.session_id;
      state.token = data.session_token;
      state.hostAlias = data.host_alias || state.hostAlias;
      state.mode = data.mode || "two_way";

      // Clean ?pin= from URL bar for privacy once connected
      if (location.search.includes("pin=") && history.replaceState) {
        try { history.replaceState(null, "", location.pathname); } catch (_) {}
      }

      enterWorkspace(data.shared_files || [], data.messages || []);
    } catch (err) {
      if (!silentAuto || err.message) {
        errEl.textContent = err.message || "Connection failed";
        errEl.classList.remove("hidden");
      }
    } finally {
      btn.disabled = false;
    }
  }

  function notifyLeaveBeacon() {
    if (!state.sessionId || !state.token) return;
    const url = "/api/v1/sessions/" + encodeURIComponent(state.sessionId) + "/leave?token=" + encodeURIComponent(state.token);
    try {
      if (navigator.sendBeacon) {
        navigator.sendBeacon(url, "");
      }
    } catch (_) {}
  }

  async function disconnectAndReset() {
    if (state.events) {
      state.events.close();
      state.events = null;
    }
    if (state.sessionId && state.token) {
      try {
        await fetch("/api/v1/sessions/" + encodeURIComponent(state.sessionId) + "?token=" + encodeURIComponent(state.token), {
          method: "DELETE",
          headers: authHeaders(),
        });
      } catch (_) {}
    }
    state.sessionId = null;
    state.token = null;
    state.feed = [];
    state.receivedFileIds.clear();
    state.seenMessageIds.clear();
    $("workspace-view").classList.add("hidden");
    $("pin-view").classList.remove("hidden");
    $("conn-pill").classList.add("hidden");
    $("leave-btn").classList.add("hidden");
    $("host-sub").classList.add("hidden");
    $("incoming-alert").classList.add("hidden");
    showToast("Disconnected");
  }

  function enterWorkspace(initialFiles, initialMessages) {
    $("pin-view").classList.add("hidden");
    $("workspace-view").classList.remove("hidden");
    $("host-sub").textContent = "Connected to " + state.hostAlias;
    $("host-sub").classList.remove("hidden");
    $("target-host-name").textContent = state.hostAlias;
    $("empty-host-name").textContent = state.hostAlias;
    $("conn-pill").classList.remove("hidden");
    $("leave-btn").classList.remove("hidden");

    state.feed = [];
    state.receivedFileIds.clear();
    state.seenMessageIds.clear();

    const now = Date.now();
    initialFiles.forEach((f, idx) => {
      state.receivedFileIds.add(f.file_id);
      state.feed.push({
        id: "in_f_" + f.file_id,
        fileId: f.file_id,
        kind: "file_in",
        name: f.relative_path || f.name,
        rawName: f.name,
        size: f.size_bytes,
        senderAlias: state.hostAlias,
        downloadUrl: buildDownloadUrl(f.file_id, f.download_url),
        ts: now - idx,
        fresh: false,
      });
    });

    initialMessages.forEach((m) => {
      if (state.seenMessageIds.has(m.message_id)) return;
      state.seenMessageIds.add(m.message_id);
      state.feed.push({
        id: "m_" + m.message_id,
        kind: "text_in",
        content: m.content,
        isUrl: Boolean(m.is_url),
        senderAlias: m.sender_alias || state.hostAlias,
        ts: m.created_at_ms || now,
        fresh: false,
      });
    });

    applyMode(state.mode);
    renderFeed();
    connectSse();
  }

  function applyMode(mode) {
    state.mode = mode || "two_way";
    const canSend = state.mode !== "download_only";
    $("composer-card").classList.toggle("hidden", !canSend);
  }

  // --- SSE Live Updates ---
  function connectSse() {
    if (state.events) state.events.close();
    const url = "/api/v1/sessions/" + encodeURIComponent(state.sessionId) + "/events?token=" + encodeURIComponent(state.token);
    const es = new EventSource(url);
    state.events = es;

    es.onopen = () => {
      $("conn-pill").classList.remove("warn");
      $("conn-text").textContent = "Connected";
    };

    es.onerror = () => {
      $("conn-pill").classList.add("warn");
      $("conn-text").textContent = "Reconnecting";
    };

    es.onmessage = (evt) => {
      if (!evt.data) return;
      let msg;
      try { msg = JSON.parse(evt.data); } catch (_) { return; }

      switch (msg.type) {
        case "item_offered": {
          const f = msg.item;
          if (!f) break;
          const dlUrl = buildDownloadUrl(f.file_id, msg.download_url);
          const displayName = f.relative_path || f.name;
          const sender = msg.sender_alias || state.hostAlias;

          // Avoid duplicate if re-emitted
          state.feed = state.feed.filter((x) => !(x.kind === "file_in" && x.fileId === f.file_id));
          state.receivedFileIds.add(f.file_id);
          const entry = {
            id: "in_f_" + f.file_id,
            fileId: f.file_id,
            kind: "file_in",
            name: displayName,
            rawName: f.name,
            size: f.size_bytes,
            senderAlias: sender,
            downloadUrl: dlUrl,
            ts: Date.now(),
            fresh: true,
          };
          state.feed.unshift(entry);
          renderFeed();

          showIncomingAlert({
            title: sender + " sent " + displayName,
            subtitle: formatBytes(f.size_bytes) + " · Tap Download to save immediately",
            downloadUrl: dlUrl,
            downloadName: f.name,
          });
          setTimeout(() => { entry.fresh = false; renderFeed(); }, 9000);
          break;
        }

        case "item_removed": {
          const fid = msg.file_id;
          if (!fid) break;
          state.receivedFileIds.delete(fid);
          state.feed = state.feed.filter((x) => !(x.kind === "file_in" && x.fileId === fid));
          renderFeed();
          break;
        }

        case "text_received": {
          const m = msg.message;
          if (!m || state.seenMessageIds.has(m.message_id)) break;
          state.seenMessageIds.add(m.message_id);
          const sender = m.sender_alias || state.hostAlias;
          const entry = {
            id: "m_" + m.message_id,
            kind: "text_in",
            content: m.content,
            isUrl: Boolean(m.is_url),
            senderAlias: sender,
            ts: m.created_at_ms || Date.now(),
            fresh: true,
          };
          state.feed.unshift(entry);
          renderFeed();

          showIncomingAlert({
            title: "Message from " + sender,
            subtitle: m.content,
            copyContent: m.content,
          });
          setTimeout(() => { entry.fresh = false; renderFeed(); }, 9000);
          break;
        }

        case "mode_changed":
          applyMode(msg.mode);
          break;

        case "session_closed":
          es.close();
          $("conn-pill").classList.add("warn");
          $("conn-text").textContent = "Disconnected";
          showToast("Session ended by host");
          break;
      }
    };
  }

  // --- Upload Controls (Guest -> Host) ---
  function initUploadControls() {
    const fileInput = $("file-input");
    const folderInput = $("folder-input");

    if (!("webkitdirectory" in folderInput)) {
      $("pick-folder-btn").classList.add("hidden");
    }

    $("pick-files-btn").addEventListener("click", () => fileInput.click());
    $("pick-folder-btn").addEventListener("click", () => folderInput.click());

    fileInput.addEventListener("change", () => {
      if (fileInput.files.length) enqueueFiles(Array.from(fileInput.files));
      fileInput.value = "";
    });
    folderInput.addEventListener("change", () => {
      if (folderInput.files.length) enqueueFiles(Array.from(folderInput.files));
      folderInput.value = "";
    });

    const dz = $("dropzone");
    ["dragenter", "dragover"].forEach((ev) =>
      dz.addEventListener(ev, (e) => {
        e.preventDefault();
        dz.classList.add("drag-over");
      })
    );
    ["dragleave", "drop"].forEach((ev) =>
      dz.addEventListener(ev, (e) => {
        e.preventDefault();
        dz.classList.remove("drag-over");
      })
    );
    dz.addEventListener("drop", async (e) => {
      const items = e.dataTransfer && e.dataTransfer.items;
      if (items && items.length && items[0].webkitGetAsEntry) {
        const collected = [];
        for (const it of Array.from(items)) {
          const entry = it.webkitGetAsEntry();
          if (entry) await traverseEntry(entry, "", collected);
        }
        if (collected.length) enqueueFiles(collected);
      } else if (e.dataTransfer && e.dataTransfer.files.length) {
        enqueueFiles(Array.from(e.dataTransfer.files));
      }
    });

    $("text-form").addEventListener("submit", async (e) => {
      e.preventDefault();
      const input = $("text-input");
      const content = input.value.trim();
      if (!content || !state.sessionId) return;
      input.value = "";
      try {
        const res = await fetch("/api/v1/sessions/" + encodeURIComponent(state.sessionId) + "/messages", {
          method: "POST",
          headers: authHeaders({ "Content-Type": "application/json" }),
          body: JSON.stringify({ content }),
        });
        if (!res.ok) throw new Error("Send failed");
        const sent = await res.json().catch(() => null);
        const mid = (sent && sent.message_id) || ("local_" + Date.now());
        state.seenMessageIds.add(mid);
        state.feed.unshift({
          id: "m_" + mid,
          kind: "text_out",
          content,
          isUrl: /^https?:\/\//i.test(content),
          senderAlias: "You",
          ts: Date.now(),
          fresh: false,
        });
        renderFeed();
        showToast("Sent");
      } catch (_) {
        showToast("Failed to send text");
      }
    });
  }

  function traverseEntry(entry, prefix, out) {
    return new Promise((resolve) => {
      if (entry.isFile) {
        entry.file((file) => {
          const rel = prefix ? prefix + "/" + file.name : file.name;
          out.push({ file, relativePath: prefix ? rel : null });
          resolve();
        }, () => resolve());
      } else if (entry.isDirectory) {
        const reader = entry.createReader();
        const nextPrefix = prefix ? prefix + "/" + entry.name : entry.name;
        const readAll = () => {
          reader.readEntries(async (entries) => {
            if (!entries.length) return resolve();
            for (const child of entries) await traverseEntry(child, nextPrefix, out);
            readAll();
          }, () => resolve());
        };
        readAll();
      } else {
        resolve();
      }
    });
  }

  async function enqueueFiles(rawList) {
    if (!state.sessionId) return;
    const normalized = rawList.map((item) => {
      if (item.file) return item;
      const rel = item.webkitRelativePath && item.webkitRelativePath.includes("/") ? item.webkitRelativePath : null;
      return { file: item, relativePath: rel };
    });

    const offerItems = normalized.map((x, idx) => ({
      file_id: "w_" + Date.now().toString(36) + "_" + idx + "_" + Math.random().toString(36).slice(2, 6),
      name: x.file.name,
      relative_path: x.relativePath,
      size_bytes: x.file.size,
      mime_type: x.file.type || null,
    }));

    let decisionsMap = new Map();
    try {
      const prep = await fetch("/api/v1/sessions/" + encodeURIComponent(state.sessionId) + "/offers", {
        method: "POST",
        headers: authHeaders({ "Content-Type": "application/json" }),
        body: JSON.stringify({ items: offerItems }),
      });
      if (!prep.ok) {
        const err = await prep.json().catch(() => ({}));
        showToast(err.error || "Host rejected transfer");
        return;
      }
      const data = await prep.json();
      (data.decisions || []).forEach((d) => decisionsMap.set(d.file_id, d));
    } catch (_) {
      showToast("Network error");
      return;
    }

    const jobs = [];
    normalized.forEach((entry, i) => {
      const meta = offerItems[i];
      const dec = decisionsMap.get(meta.file_id);
      const job = {
        id: "out_f_" + meta.file_id,
        kind: "file_out",
        fileId: meta.file_id,
        file: entry.file,
        name: meta.relative_path || meta.name,
        size: meta.size_bytes,
        offset: dec ? dec.resume_offset : 0,
        status: dec && !dec.accepted ? "failed" : "queued",
        error: dec && !dec.accepted ? dec.reject_reason || "Rejected" : null,
        loaded: 0,
        speed: 0,
        eta: null,
        xhr: null,
        ts: Date.now() + i,
      };
      state.feed.unshift(job);
      if (job.status === "queued") jobs.push(job);
    });
    renderFeed();

    const large = jobs.filter((j) => j.size >= 8 * 1024 * 1024);
    const small = jobs.filter((j) => j.size < 8 * 1024 * 1024);
    await runPool(small, 3, uploadSingleFile);
    await runPool(large, 1, uploadSingleFile);
  }

  async function runPool(items, limit, worker) {
    let idx = 0;
    const workers = Array.from({ length: Math.min(limit, items.length) }, async () => {
      while (idx < items.length) {
        const item = items[idx++];
        await worker(item);
      }
    });
    await Promise.all(workers);
  }

  function uploadSingleFile(job) {
    return new Promise((resolve) => {
      if (job.status === "cancelled") return resolve();
      job.status = "active";
      const xhr = new XMLHttpRequest();
      job.xhr = xhr;

      const url = "/api/v1/sessions/" + encodeURIComponent(state.sessionId) + "/files/" + encodeURIComponent(job.fileId);
      xhr.open("PUT", url, true);
      if (state.token) xhr.setRequestHeader("Authorization", "Bearer " + state.token);
      xhr.setRequestHeader("X-Offset", String(job.offset || 0));
      xhr.setRequestHeader("X-File-Name", encodeURIComponent(job.file.name));

      const started = performance.now();
      let lastRender = 0;

      xhr.upload.onprogress = (ev) => {
        if (!ev.lengthComputable) return;
        job.loaded = job.offset + ev.loaded;
        const elapsed = (performance.now() - started) / 1000;
        if (elapsed > 0.15) {
          job.speed = ev.loaded / elapsed;
          job.eta = job.speed > 0 ? (job.size - job.loaded) / job.speed : null;
        }
        const now = performance.now();
        if (now - lastRender > 120) {
          lastRender = now;
          renderFeed();
        }
      };

      xhr.onload = () => {
        job.xhr = null;
        if (xhr.status >= 200 && xhr.status < 300) {
          job.status = "completed";
          job.loaded = job.size;
          job.eta = 0;
          showToast("Sent " + job.file.name);
        } else {
          job.status = "failed";
          job.error = "HTTP " + xhr.status;
        }
        renderFeed();
        resolve();
      };

      xhr.onerror = () => {
        job.xhr = null;
        job.status = "failed";
        job.error = "Connection lost";
        renderFeed();
        resolve();
      };

      xhr.onabort = () => {
        job.xhr = null;
        job.status = "cancelled";
        renderFeed();
        resolve();
      };

      const body = job.offset > 0 ? job.file.slice(job.offset) : job.file;
      xhr.send(body);
      renderFeed();
    });
  }

  // --- Unified Live Stream Renderer ---
  function renderFeed() {
    const list = $("feed-list");
    const items = state.feed;
    $("feed-count").textContent = String(items.length);
    $("feed-empty").classList.toggle("hidden", items.length > 0);

    const incomingFilesCount = items.filter((x) => x.kind === "file_in").length;
    const dlAll = $("download-all-btn");
    if (incomingFilesCount >= 2 && state.sessionId) {
      dlAll.href = "/api/v1/sessions/" + encodeURIComponent(state.sessionId) + "/archive.zip?token=" + encodeURIComponent(state.token);
      dlAll.classList.remove("hidden");
    } else {
      dlAll.classList.add("hidden");
    }

    list.innerHTML = "";

    items.slice(0, 120).forEach((item) => {
      const row = document.createElement("div");
      const isIn = item.kind === "file_in" || item.kind === "text_in";
      row.className = "feed-item " + (isIn ? "incoming" : "outgoing") + (item.fresh ? " fresh" : "");

      const top = document.createElement("div");
      top.className = "item-top";

      const main = document.createElement("div");
      main.className = "item-main";

      const kicker = document.createElement("div");
      kicker.className = "item-kicker " + (isIn ? "in" : "out");
      kicker.textContent = isIn
        ? ("↓ From " + (item.senderAlias || state.hostAlias))
        : (item.kind === "file_out" ? "↑ Sent by You" : "↑ You · Sent");
      if (item.fresh) {
        const tag = document.createElement("span");
        tag.className = "new-tag";
        tag.textContent = "NEW";
        kicker.appendChild(tag);
      }
      main.appendChild(kicker);

      const actions = document.createElement("div");
      actions.className = "item-actions";

      if (item.kind === "file_in") {
        const name = document.createElement("div");
        name.className = "item-name";
        name.textContent = item.name;
        const meta = document.createElement("div");
        meta.className = "item-meta mono";
        meta.textContent = formatBytes(item.size);
        main.appendChild(name);
        main.appendChild(meta);

        const dl = document.createElement("a");
        dl.className = "btn primary sm";
        dl.href = item.downloadUrl;
        dl.setAttribute("download", item.rawName || item.name);
        dl.textContent = "Download";
        actions.appendChild(dl);

        top.appendChild(main);
        top.appendChild(actions);
        row.appendChild(top);
      } else if (item.kind === "file_out") {
        const pct = item.size > 0 ? Math.min(100, Math.round((item.loaded / item.size) * 100)) : item.status === "completed" ? 100 : 0;
        const name = document.createElement("div");
        name.className = "item-name";
        name.textContent = item.name;
        const meta = document.createElement("div");
        meta.className = "item-meta mono";
        if (item.status === "active") {
          meta.textContent = formatBytes(item.loaded) + " / " + formatBytes(item.size) + " · " + formatSpeed(item.speed) + (item.eta ? " · " + formatEta(item.eta) : "");
        } else if (item.status === "completed") {
          meta.textContent = formatBytes(item.size) + " · ✓ Sent";
        } else if (item.status === "failed") {
          meta.textContent = item.error || "Failed";
        } else if (item.status === "cancelled") {
          meta.textContent = "Cancelled";
        } else {
          meta.textContent = formatBytes(item.size) + " · Queued";
        }
        main.appendChild(name);
        main.appendChild(meta);

        if (item.status === "active" || item.status === "queued") {
          const cancelBtn = document.createElement("button");
          cancelBtn.className = "btn danger sm";
          cancelBtn.type = "button";
          cancelBtn.textContent = "Cancel";
          cancelBtn.addEventListener("click", () => {
            item.status = "cancelled";
            if (item.xhr) item.xhr.abort();
            renderFeed();
          });
          actions.appendChild(cancelBtn);
        }

        top.appendChild(main);
        if (actions.childNodes.length) top.appendChild(actions);
        row.appendChild(top);

        const track = document.createElement("div");
        track.className = "progress-track";
        const fill = document.createElement("div");
        fill.className = "progress-fill" + (item.status === "completed" ? " done" : item.status === "failed" ? " err" : "");
        fill.style.width = pct + "%";
        track.appendChild(fill);
        row.appendChild(track);
      } else {
        // text_in or text_out
        const body = document.createElement("div");
        body.className = "item-text-body";
        body.textContent = item.content;
        main.appendChild(body);

        const copyBtn = document.createElement("button");
        copyBtn.className = "btn secondary sm";
        copyBtn.type = "button";
        copyBtn.textContent = "Copy";
        copyBtn.addEventListener("click", () => copyText(item.content));
        actions.appendChild(copyBtn);

        if (item.isUrl && /^https?:\/\//i.test(item.content.trim())) {
          const openA = document.createElement("a");
          openA.className = "btn primary sm";
          openA.href = item.content.trim();
          openA.target = "_blank";
          openA.rel = "noopener noreferrer";
          openA.textContent = "Open";
          actions.appendChild(openA);
        }

        top.appendChild(main);
        top.appendChild(actions);
        row.appendChild(top);
      }

      list.appendChild(row);
    });
  }

  init();
})();
