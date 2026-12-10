// AttachBar: setzt Dateien aus der Schnellauswahl (⌥ Leertaste) direkt in die Seite ein: ins Upload-Feld
// oder per Einfügen ins Textfeld, ohne Dateidialog und ohne Drag-and-drop. Zeigt selbst nichts an.
(() => {
  if (window.__attachbarLoaded) return;
  window.__attachbarLoaded = true;

  let lastInput = null; // zuletzt benutztes Upload-Feld (Ziel für die Schnellauswahl)

  const send = (msg) =>
    new Promise((resolve) => {
      try {
        chrome.runtime.sendMessage(msg, (resp) => {
          const err = chrome.runtime.lastError;
          resolve(err ? { ok: false, error: err.message } : resp || { ok: false, error: "No response" });
        });
      } catch (e) {
        resolve({ ok: false, error: "The extension was reloaded, please reload the page" });
      }
    });

  function isVisible(el) {
    if (!el || !el.isConnected) return false;
    const r = el.getBoundingClientRect();
    if (r.width < 1 || r.height < 1) return false;
    const s = getComputedStyle(el);
    return s.visibility !== "hidden" && s.display !== "none" && Number(s.opacity) > 0.05;
  }

  function climb(el) {
    let cur = el.parentElement;
    for (let i = 0; i < 6 && cur && cur !== document.body; i++, cur = cur.parentElement) {
      if (!isVisible(cur)) continue;
      const r = cur.getBoundingClientRect();
      if (r.width >= 120 && r.height >= 32 && r.width < innerWidth * 0.95 && r.height < innerHeight * 0.8) return cur;
    }
    return null;
  }

  // Sichtbares Element, an dem die Leiste hängt: das Feld selbst, sein Label oder die Dropzone drumherum.
  function anchorFor(input) {
    if (isVisible(input) && input.getBoundingClientRect().width >= 60) return input;
    if (input.id) {
      const label = document.querySelector(`label[for="${CSS.escape(input.id)}"]`);
      if (label && isVisible(label)) return label.getBoundingClientRect().width >= 120 ? label : climb(label) || label;
    }
    const wrapLabel = input.closest("label");
    if (wrapLabel && isVisible(wrapLabel)) return wrapLabel;
    return climb(input);
  }

  function b64ToBytes(b64) {
    const bin = atob(b64);
    const out = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
    return out;
  }

  // Datei stückweise über die App lesen (nur Dateien, für die die App ein Token ausgestellt hat).
  async function fetchFile(c) {
    const chunks = [];
    let offset = 0;
    let meta = null;
    for (;;) {
      const r = await send({ type: "read", path: c.path, token: c.token, offset });
      if (!r?.ok) throw new Error(r?.error || "Lesefehler");
      const bytes = b64ToBytes(r.data);
      chunks.push(bytes);
      offset += bytes.length;
      meta = r;
      if (r.done || bytes.length === 0) break;
    }
    return new File(chunks, meta.name, { type: meta.mime, lastModified: Math.round((c.modified || Date.now() / 1000) * 1000) });
  }

  function setInputFiles(input, file) {
    const dt = new DataTransfer();
    if (input.multiple) for (const f of input.files || []) dt.items.add(f);
    dt.items.add(file);
    input.files = dt.files;
    input.dispatchEvent(new Event("input", { bubbles: true }));
    input.dispatchEvent(new Event("change", { bubbles: true }));
    lastInput = input;
  }

  // ----- Schnellauswahl: Datei aus der App in diese Seite einsetzen -----

  function deepActive() {
    let el = document.activeElement;
    while (el?.shadowRoot?.activeElement) el = el.shadowRoot.activeElement;
    return el;
  }

  function isEditable(el) {
    if (!el) return false;
    if (el.isContentEditable) return true;
    if (el.tagName === "TEXTAREA") return !el.readOnly && !el.disabled;
    if (el.tagName === "INPUT") return /^(text|search|email|url)?$/.test(el.type) && !el.readOnly && !el.disabled;
    return false;
  }

  function accepts(input, file) {
    const accept = (input.accept || "").split(",").map((a) => a.trim().toLowerCase()).filter(Boolean);
    if (!accept.length) return true;
    const ext = "." + extOf(file.name);
    const mime = (file.type || "").toLowerCase();
    return accept.some((a) => a === ext || a === mime || (a.endsWith("/*") && mime.startsWith(a.slice(0, -1))) || a === "*/*");
  }

  // Bestes Upload-Feld: zuletzt benutzt, sonst sichtbar und nah an der Bildschirmmitte.
  function bestInput(file) {
    const inputs = [...document.querySelectorAll('input[type="file"]')].filter((i) => !i.disabled && accepts(i, file));
    if (lastInput && inputs.includes(lastInput)) return lastInput;
    const scored = inputs.map((i) => {
      const a = anchorFor(i);
      if (!a || !isVisible(a)) return { i, d: Infinity };
      const r = a.getBoundingClientRect();
      const inView = r.bottom > 0 && r.top < innerHeight;
      return { i, d: inView ? Math.abs(r.top + r.height / 2 - innerHeight / 2) : 1e6 + Math.abs(r.top) };
    });
    scored.sort((x, y) => x.d - y.d);
    if (scored.length && scored[0].d !== Infinity) return scored[0].i;
    return inputs.length === 1 ? inputs[0] : null; // einziges (unsichtbares) Feld, z. B. hinter einer Dropzone
  }

  async function insertFile(c) {
    let file;
    try { file = await fetchFile(c); } catch (e) { return { ok: false, error: String(e?.message || e) }; }
    const ae = deepActive();
    if (ae?.matches?.('input[type="file"]')) { setInputFiles(ae, file); return { ok: true, how: "input" }; }
    if (isEditable(ae)) {
      const dt = new DataTransfer();
      dt.items.add(file);
      const ev = new ClipboardEvent("paste", { clipboardData: dt, bubbles: true, cancelable: true, composed: true });
      ae.dispatchEvent(ev);
      if (ev.defaultPrevented) return { ok: true, how: "paste" };
    }
    const input = bestInput(file);
    if (input) { setInputFiles(input, file); return { ok: true, how: "input" }; }
    return { ok: false, error: "No upload field on this page" };
  }

  // Nur der Frame mit dem Fokus antwortet (bei iframes), sonst der oberste.
  function isTargetFrame() {
    const focusInChild = document.hasFocus() && /^(IFRAME|FRAME)$/.test(document.activeElement?.tagName || "");
    if (window === window.top) return !focusInChild;
    return document.hasFocus() && !focusInChild;
  }

  chrome.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
    if (msg?.type !== "insert" || !isTargetFrame()) return false;
    insertFile(msg.file).then(sendResponse);
    return true;
  });

  // Merken, welches Upload-Feld zuletzt angeklickt wurde (das Feld selbst, sein Label oder die Dropzone).
  addEventListener("pointerdown", (e) => {
    for (const input of document.querySelectorAll('input[type="file"]')) {
      const a = anchorFor(input);
      if (e.target === input || a?.contains(e.target)) { lastInput = input; return; }
    }
  }, { capture: true, passive: true });
})();
