// Runs only while the popup is open. It never reads or changes the page itself:
// it takes one screenshot when the button is pressed and hands it to the app.
const api = globalThis.browser ?? globalThis.chrome;

function isLinkedIn(address) {
  try {
    const { protocol, hostname } = new URL(address);
    return protocol === "https:" && (hostname === "linkedin.com" || hostname.endsWith(".linkedin.com"));
  } catch {
    return false;
  }
}

async function capture(kind, note) {
  const [tab] = await api.tabs.query({ active: true, currentWindow: true });
  if (!tab || !isLinkedIn(tab.url)) throw new Error("Open a LinkedIn page first.");
  const image = await api.tabs.captureVisibleTab(tab.windowId, { format: "jpeg", quality: 92 });
  // Safari ignores the first argument and always talks to the app that contains the extension.
  const reply = await api.runtime.sendNativeMessage("LinkLog", {
    url: tab.url, title: tab.title ?? "", kind, note, image
  });
  if (!reply?.ok) throw new Error(reply?.error ?? "LinkLog didn't confirm the save.");
}

const button = document.getElementById("capture");
const status = document.getElementById("status");

document.getElementById("form").addEventListener("submit", async (event) => {
  event.preventDefault();
  button.disabled = true;
  status.className = "";
  status.textContent = "Saving…";
  try {
    await capture(document.getElementById("kind").value, document.getElementById("note").value.trim());
    status.textContent = "Saved. Open LinkLog to see it.";
    document.getElementById("note").value = "";
  } catch (error) {
    status.className = "error";
    status.textContent = error?.message || "The capture didn't work.";
  } finally {
    button.disabled = false;
  }
});
