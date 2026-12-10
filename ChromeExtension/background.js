// Verbindet die Seiten mit der AttachBar-App (Chrome Native Messaging).
// - Einzelanfragen der Seiten (Vorschläge, Datei lesen) gehen per sendNativeMessage an die App.
// - Eine dauerhafte Verbindung (connectNative) nimmt Aufträge der Schnellauswahl entgegen:
//   "insert" = Datei im aktiven Tab einsetzen.
// Es werden nur Upload-Feld-Beschriftungen, Überschriften und der Seitentitel an die lokale App geschickt, nichts ins Netz.
const HOST = "local.attachbar";
let port = null;
let retry = null;

function connect() {
  if (port) return;
  clearTimeout(retry);
  try {
    port = chrome.runtime.connectNative(HOST);
  } catch {
    port = null;
    retry = setTimeout(connect, 10000);
    return;
  }
  port.onMessage.addListener(onHostMessage);
  port.onDisconnect.addListener(() => {
    void chrome.runtime.lastError;
    port = null;
    retry = setTimeout(connect, 10000);
  });
}

async function onHostMessage(msg) {
  if (msg?.type !== "insert") return;
  let result;
  try {
    const [tab] = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
    if (!tab?.id) throw new Error("No active tab");
    result = await chrome.tabs.sendMessage(tab.id, { type: "insert", file: msg.file });
    if (!result) throw new Error("The page did not respond");
  } catch (e) {
    result = { ok: false, error: String(e?.message || e) };
  }
  port?.postMessage({ type: "insertResult", id: msg.id, ok: !!result.ok, error: result.error || null, how: result.how || null });
}

chrome.runtime.onStartup.addListener(connect);
chrome.runtime.onInstalled.addListener(connect);
connect();

// After an AttachBar update the app ships a newer copy of this extension: reload it automatically.
function checkForUpdate() {
  chrome.runtime.sendNativeMessage(HOST, { type: "ping" }, (resp) => {
    if (chrome.runtime.lastError || !resp?.extensionVersion) return;
    if (resp.extensionVersion !== chrome.runtime.getManifest().version) chrome.runtime.reload();
  });
}
checkForUpdate();
setInterval(checkForUpdate, 30 * 60 * 1000);

chrome.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
  if (msg?.type === "openPicker") {
    connect();
    if (port) port.postMessage({ type: "openPicker" });
    sendResponse({ ok: !!port });
    return false;
  }
  if (!["ping", "read"].includes(msg?.type)) return false;
  chrome.runtime.sendNativeMessage(HOST, msg, (resp) => {
    if (chrome.runtime.lastError) {
      sendResponse({ ok: false, error: chrome.runtime.lastError.message });
    } else {
      sendResponse(resp);
    }
  });
  return true; // Antwort kommt asynchron
});
