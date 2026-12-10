// Shows whether the extension can reach the AttachBar app.
const status = document.getElementById("status");
const hint = document.getElementById("hint");

chrome.runtime.sendNativeMessage("local.attachbar", { type: "ping" }, (resp) => {
  const err = chrome.runtime.lastError;
  if (err || !resp?.ok) {
    status.className = "err";
    status.textContent = "No connection to the app: " + (err?.message || resp?.error || "unknown error");
    hint.textContent = "Start the AttachBar app once (it registers itself with Chrome), then quit Chrome completely and open it again.";
    return;
  }
  status.className = "ok";
  status.textContent = "Connected to the AttachBar app.";
  hint.textContent = "Press ⌥ Space to pick a file. It is inserted into the upload field you clicked last.";
});
