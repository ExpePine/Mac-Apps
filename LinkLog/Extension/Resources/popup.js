// Runs only when the toolbar button is pressed, and saves straight away.
// LinkedIn: takes one screenshot, without reading the page. Naukri: also reads the job description.
const api = globalThis.browser ?? globalThis.chrome;

function siteOf(address) {
  try {
    const { protocol, hostname } = new URL(address);
    if (protocol !== "https:") return "";
    return ["linkedin.com", "naukri.com"].find((s) => hostname === s || hostname.endsWith("." + s)) ?? "";
  } catch {
    return "";
  }
}

async function save() {
  const [tab] = await api.tabs.query({ active: true, currentWindow: true });
  const site = siteOf(tab?.url);
  if (!site) throw new Error("Open a LinkedIn page or a Naukri job first.");

  const message = { url: tab.url, title: tab.title ?? "" };
  if (site === "naukri.com") {
    const [read] = await api.scripting.executeScript({ target: { tabId: tab.id }, files: ["job-reader.js"] });
    message.job = read?.result;
    if (!message.job?.title || (message.job.description ?? "").length < 100) {
      throw new Error("No job description found. Open one job, then press the button again.");
    }
  }
  message.image = await api.tabs.captureVisibleTab(tab.windowId, { format: "jpeg", quality: 92 });
  // Safari ignores the first argument and always talks to the app that contains the extension.
  const reply = await api.runtime.sendNativeMessage("LinkLog", message);
  if (!reply?.ok) throw new Error(reply?.error ?? "LinkLog didn't confirm the save.");
  return message.job ? `Job saved: ${message.job.title}` : "LinkedIn page saved";
}

const status = document.getElementById("status");
const again = document.getElementById("again");

async function run() {
  again.hidden = true;
  status.className = "";
  status.textContent = "Saving…";
  try {
    status.textContent = await save();
    status.className = "saved";
  } catch (error) {
    status.className = "error";
    status.textContent = error?.message || "That didn't work.";
    again.hidden = false;
  }
}

again.addEventListener("click", run);
run();
