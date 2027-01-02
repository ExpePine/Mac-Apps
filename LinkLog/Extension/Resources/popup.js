// Runs only when the toolbar button is pressed, and saves straight away.
// Pasted JD lines are saved from any page.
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

const $ = (id) => document.getElementById(id);
const currentTab = api.tabs.query({ active: true, currentWindow: true }).then(([tab]) => tab);

// Safari ignores the first argument and always talks to the app that contains the extension.
async function send(message) {
  const reply = await api.runtime.sendNativeMessage("LinkLog", message);
  if (!reply?.ok) throw new Error(reply?.error ?? "LinkLog didn't confirm the save.");
}

// Opening the button again on a LinkedIn job, to paste lines, shouldn't take another screenshot.
const isLinkedInJob = (tab) => siteOf(tab?.url) === "linkedin.com" && new URL(tab.url).pathname.startsWith("/jobs/");

async function save(again) {
  const tab = await currentTab;
  const site = siteOf(tab?.url);
  if (!site) return "";
  if (!again && isLinkedInJob(tab) && localStorage.getItem("lastJob") === tab.url) return "This page is already saved";

  const message = { url: tab.url, title: tab.title ?? "" };
  if (site === "naukri.com") {
    const [read] = await api.scripting.executeScript({ target: { tabId: tab.id }, files: ["job-reader.js"] });
    message.job = read?.result;
    if (!message.job?.title || (message.job.description ?? "").length < 100) {
      throw new Error("No job description found. Open one job, then press the button again.");
    }
  }
  message.image = await api.tabs.captureVisibleTab(tab.windowId, { format: "jpeg", quality: 92 });
  await send(message);
  if (isLinkedInJob(tab)) localStorage.setItem("lastJob", tab.url);
  return message.job ? `Job saved: ${message.job.title}` : "LinkedIn page saved";
}

async function run(again) {
  $("again").hidden = true;
  $("status").className = "";
  $("status").textContent = "Saving…";
  try {
    $("status").textContent = await save(again);
    $("status").className = "saved";
    if ($("status").textContent === "This page is already saved") {
      $("again").textContent = "Save it again";
      $("again").hidden = false;
    }
  } catch (error) {
    $("status").className = "error";
    $("status").textContent = error?.message || "That didn't work.";
    $("again").textContent = "Try again";
    $("again").hidden = false;
  }
}

let saving = run(false);
$("again").addEventListener("click", () => { saving = run(true); });

$("paste").addEventListener("submit", async (event) => {
  event.preventDefault();
  const lines = $("lines").value;
  $("add").disabled = true;
  $("added").className = "";
  $("added").textContent = "Adding…";
  try {
    if (!lines.trim()) throw new Error("Paste some lines first.");
    await saving; // so the app can match the lines to this job
    const tab = await currentTab;
    await send({ url: tab?.url ?? "", title: tab?.title ?? "", lines });
    $("lines").value = "";
    $("added").className = "saved";
    $("added").textContent = "Lines added";
  } catch (error) {
    $("added").className = "error";
    $("added").textContent = error?.message || "That didn't work.";
  }
  $("add").disabled = false;
});
$("lines").focus();
