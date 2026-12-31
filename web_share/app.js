(function () {
  "use strict";

  const $ = (id) => document.getElementById(id);

  const state = {
    sessionId: null,
    token: null,
    hostAlias: "",
    mode: "two_way",
    events: null,
    receivedFiles: new Map(),
    receivedTexts: [],
    uploads: [],
    activeTab: "send",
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

  // --- Helpers ---
  function formatBytes(n) {
    if (n === 0) return "0 B";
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
    toastTimer = setTimeout(() => el.classList.add("hidden"), 2400);
  }

  // Plain-HTTP safe clipboard copy (falls back when navigator.clipboard is unavailable)
  async function copyText(text) {
    if (navigator.clipboard && window.isSecureContext) {
      try {
        await navigator.clipboard.writeText(text);
        showToast("Copied");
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
      showToast("Copied");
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

  // --- Bootstrap / Info ---
  async function init() {
    initTheme();
    initMobileTabs();
    initUploadControls();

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
        if (!info.require_pin) {
          $("pin-input").required = false;
          $("pin-input").classList.add("hidden");
        }
      }
    } catch (_) {}

    // Support pre-filled ?pin=xxxx from QR code
    const params = new URLSearchParams(location.search);
    const urlPin = params.get("pin");
    if (urlPin) {
      $("pin-input").value = urlPin;
    }

    $("pin-form").addEventListener("submit", onPinSubmit);
  }

  async function onPinSubmit(e) {
    e.preventDefault();
    const errEl = $("pin-error");
    errEl.classList.add("hidden");
    const btn = $("pin-submit");
    btn.disabled = true;

    try {
      const pin = $("pin-input").value.trim();
      const guestName = $("guest-name-input").value.trim() || detectBrowserName();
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

      enterWorkspace(data.shared_files || [], data.messages || []);
    } catch (err) {
      errEl.textContent = err.message || "Connection failed";
      errEl.classList.remove("hidden");
    } finally {
      btn.disabled = false;
    }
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

  function enterWorkspace(initialFiles, initialMessages) {
    $("pin-view").classList.add("hidden");
    $("workspace-view").classList.remove("hidden");
    $("host-badge").textContent = state.hostAlias;
    $("host-badge").classList.remove("hidden");
    $("conn-pill").classList.remove("hidden");

    applyMode(state.mode);
    initialFiles.forEach((f) => state.receivedFiles.set(f.file_id, f));
    initialMessages.forEach((m) => state.receivedTexts.unshift(m));
    renderReceiveList();
    connectSse();
  }

  function applyMode(mode) {
    state.mode = mode;
    const canSend = mode === "two_way" || mode === "upload_only";
    const canRecv = mode === "two_way" || mode === "download_only";

    $("send-controls").classList.toggle("hidden", !canSend);
    $("send-disabled-box").classList.toggle("hidden", canSend);
    $("receive-controls").classList.toggle("hidden", !canRecv);
    $("receive-disabled-box").classList.toggle("hidden", canRecv);
    $("send-mode-note").textContent = mode === "two_way" ? "Two-Way" : mode === "upload_only" ? "Upload Only" : "Download Only";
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
        case "item_offered":
          state.receivedFiles.set(msg.item.file_id, {
            file_id: msg.item.file_id,
            name: msg.item.name,
            relative_path: msg.item.relative_path,
            size_bytes: msg.item.size_bytes,
            download_url: msg.download_url,
          });
          renderReceiveList();
          showToast("New file: " + msg.item.name);
          break;
        case "text_received":
          if (msg.message && msg.message.direction === "incoming") {
            // Host -> guest text arrives here
          }
          if (msg.message) {
            state.receivedTexts.unshift(msg.message);
            renderReceiveList();
          }
          break;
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

  // --- Mobile Tabs ---
  function initMobileTabs() {
    $("tab-send").addEventListener("click", () => setTab("send"));
    $("tab-receive").addEventListener("click", () => setTab("receive"));
    setTab("send");
  }

  function setTab(tab) {
    state.activeTab = tab;
    $("tab-send").classList.toggle("active", tab === "send");
    $("tab-receive").classList.toggle("active", tab === "receive");
    $("panel-send").classList.toggle("mobile-hidden", tab !== "send");
    $("panel-receive").classList.toggle("mobile-hidden", tab !== "receive");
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
        showToast("Text sent");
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

    // Step 1: Prepare batch on host (free-space check + resume offset)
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
      };
      state.uploads.unshift(job);
      if (job.status === "queued") jobs.push(job);
    });
    renderUploads();

    // Adaptive concurrency: sequential for large files (>= 8 MB), up to 3 concurrent for small files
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
          renderUploads();
        }
      };

      xhr.onload = () => {
        job.xhr = null;
        if (xhr.status >= 200 && xhr.status < 300) {
          job.status = "completed";
          job.loaded = job.size;
          job.eta = 0;
        } else {
          job.status = "failed";
          job.error = "HTTP " + xhr.status;
        }
        renderUploads();
        resolve();
      };

      xhr.onerror = () => {
        job.xhr = null;
        job.status = "failed";
        job.error = "Connection lost";
        renderUploads();
        resolve();
      };

      xhr.onabort = () => {
        job.xhr = null;
        job.status = "cancelled";
        renderUploads();
        resolve();
      };

      const body = job.offset > 0 ? job.file.slice(job.offset) : job.file;
      xhr.send(body);
      renderUploads();
    });
  }

  function renderUploads() {
    const container = $("upload-list");
    container.innerHTML = "";
    state.uploads.slice(0, 50).forEach((job) => {
      const pct = job.size > 0 ? Math.min(100, Math.round((job.loaded / job.size) * 100)) : job.status === "completed" ? 100 : 0;
      const row = document.createElement("div");
      row.className = "item-row";

      const top = document.createElement("div");
      top.className = "item-top";

      const main = document.createElement("div");
      main.className = "item-main";
      const name = document.createElement("div");
      name.className = "item-name";
      name.textContent = job.name;

      const meta = document.createElement("div");
      meta.className = "item-meta mono";
      if (job.status === "active") {
        meta.textContent = formatBytes(job.loaded) + " / " + formatBytes(job.size) + " · " + formatSpeed(job.speed) + (job.eta ? " · " + formatEta(job.eta) : "");
      } else if (job.status === "completed") {
        meta.textContent = formatBytes(job.size) + " · Sent";
      } else if (job.status === "failed") {
        meta.textContent = job.error || "Failed";
      } else if (job.status === "cancelled") {
        meta.textContent = "Cancelled";
      } else {
        meta.textContent = formatBytes(job.size) + " · Queued";
      }

      main.appendChild(name);
      main.appendChild(meta);
      top.appendChild(main);

      if (job.status === "active" || job.status === "queued") {
        const cancelBtn = document.createElement("button");
        cancelBtn.className = "btn danger sm";
        cancelBtn.type = "button";
        cancelBtn.textContent = "Cancel";
        cancelBtn.addEventListener("click", () => {
          job.status = "cancelled";
          if (job.xhr) job.xhr.abort();
          renderUploads();
        });
        top.appendChild(cancelBtn);
      }

      const track = document.createElement("div");
      track.className = "progress-track";
      const fill = document.createElement("div");
      fill.className = "progress-fill" + (job.status === "completed" ? " done" : job.status === "failed" ? " err" : "");
      fill.style.width = pct + "%";
      track.appendChild(fill);

      row.appendChild(top);
      row.appendChild(track);
      container.appendChild(row);
    });
  }

  // --- Receive List (Host -> Guest) ---
  function renderReceiveList() {
    const list = $("receive-list");
    const files = Array.from(state.receivedFiles.values());
    const texts = state.receivedTexts;
    const total = files.length + texts.length;

    $("receive-empty").classList.toggle("hidden", total > 0);
    $("receive-count").textContent = String(total);
    $("receive-count").classList.toggle("hidden", total === 0);

    const dlAll = $("download-all-btn");
    if (files.length >= 2 && state.sessionId) {
      dlAll.href = "/api/v1/sessions/" + encodeURIComponent(state.sessionId) + "/archive.zip?token=" + encodeURIComponent(state.token);
      dlAll.classList.remove("hidden");
    } else {
      dlAll.classList.add("hidden");
    }

    list.innerHTML = "";

    texts.forEach((m) => {
      const row = document.createElement("div");
      row.className = "item-row";
      const top = document.createElement("div");
      top.className = "item-top";

      const main = document.createElement("div");
      main.className = "item-main";
      const body = document.createElement("div");
      body.className = "item-text-body";
      body.textContent = m.content;
      const meta = document.createElement("div");
      meta.className = "item-meta";
      meta.textContent = (m.sender_alias || state.hostAlias) + " · Text";
      main.appendChild(body);
      main.appendChild(meta);

      const actions = document.createElement("div");
      actions.className = "item-actions";
      const copyBtn = document.createElement("button");
      copyBtn.className = "btn secondary sm";
      copyBtn.type = "button";
      copyBtn.textContent = "Copy";
      copyBtn.addEventListener("click", () => copyText(m.content));
      actions.appendChild(copyBtn);

      if (m.is_url && /^https?:\/\//i.test(m.content.trim())) {
        const openA = document.createElement("a");
        openA.className = "btn primary sm";
        openA.href = m.content.trim();
        openA.target = "_blank";
        openA.rel = "noopener noreferrer";
        openA.textContent = "Open";
        actions.appendChild(openA);
      }

      top.appendChild(main);
      top.appendChild(actions);
      row.appendChild(top);
      list.appendChild(row);
    });

    files.forEach((f) => {
      const row = document.createElement("div");
      row.className = "item-row";
      const top = document.createElement("div");
      top.className = "item-top";

      const main = document.createElement("div");
      main.className = "item-main";
      const name = document.createElement("div");
      name.className = "item-name";
      name.textContent = f.relative_path || f.name;
      const meta = document.createElement("div");
      meta.className = "item-meta mono";
      meta.textContent = formatBytes(f.size_bytes);
      main.appendChild(name);
      main.appendChild(meta);

      const dl = document.createElement("a");
      dl.className = "btn primary sm";
      const base = f.download_url || ("/api/v1/sessions/" + encodeURIComponent(state.sessionId) + "/files/" + encodeURIComponent(f.file_id));
      dl.href = base + (base.includes("?") ? "&" : "?") + "token=" + encodeURIComponent(state.token);
      dl.setAttribute("download", f.name);
      dl.textContent = "Download";

      top.appendChild(main);
      top.appendChild(dl);
      row.appendChild(top);
      list.appendChild(row);
    });
  }

  init();
})();
