import { app } from "../../scripts/app.js";

const PLAN_URL = "/ai-station/workflow-assets/plan";
const PREPARE_URL = "/ai-station/workflow-assets/prepare";
const EXTENSION_NAME = "AIStation.WorkflowAssetsPreflight";

let panel;
let lastSignature = "";
let planTimer;
let requestInFlight = false;
let manualOpen = false;

function graphSignature() {
  try {
    return JSON.stringify(app.graph?.serialize?.() || {});
  } catch {
    return "";
  }
}

function formatBytes(bytes) {
  const value = Number(bytes);
  if (!Number.isFinite(value) || value < 0) return "size unavailable";
  if (value < 1024 ** 2) return `${Math.max(1, Math.round(value / 1024))} KB`;
  if (value < 1024 ** 3) return `${(value / 1024 ** 2).toFixed(1)} MB`;
  return `${(value / 1024 ** 3).toFixed(2)} GB`;
}

function setMessage(message, tone = "muted") {
  if (!panel) return;
  panel.querySelector("[data-ai-station-message]").textContent = message;
  panel.dataset.tone = tone;
}

function setPlan(plan, automatic = false) {
  if (!panel) return;
  const list = panel.querySelector("[data-ai-station-list]");
  const prepare = panel.querySelector("[data-ai-station-prepare]");
  list.replaceChildren();

  const missing = Array.isArray(plan?.missing) ? plan.missing : [];
  const unknown = Array.isArray(plan?.unknownDependencies) ? plan.unknownDependencies : [];
  const total = plan?.totalBytes ?? plan?.missingSizeBytes ?? plan?.bytes ?? plan?.total_bytes;
  if (!missing.length && !unknown.length && !plan?.unsuitableReason) {
    if (automatic && !manualOpen) {
      panel.remove();
      return;
    }
    setMessage("All required workflow assets are available.", "ok");
    prepare.hidden = true;
    return;
  }
  missing.slice(0, 12).forEach((item) => {
    const row = document.createElement("li");
    const name = item?.name || item?.path || item?.filename || "Required asset";
    const size = formatBytes(item?.bytes ?? item?.sizeBytes ?? item?.size_bytes);
    row.textContent = `${name} · ${size}`;
    list.append(row);
  });
  if (missing.length > 12) {
    const row = document.createElement("li");
    row.textContent = `…and ${missing.length - 12} more`;
    list.append(row);
  }
  const suffix = total == null ? "Total size is unknown." : `Total download: ${formatBytes(total)}.`;
  const diagnostics = [
    plan?.ramAvailableBytes != null ? `RAM available: ${formatBytes(plan.ramAvailableBytes)}.` : "",
    plan?.diskFreeBytes != null ? `Disk free: ${formatBytes(plan.diskFreeBytes)}.` : "",
    plan?.vramAvailableBytes > 0 ? `VRAM available: ${formatBytes(plan.vramAvailableBytes)}.` : "",
  ].filter(Boolean).join(" ");
  const blocked = plan?.unsuitableReason || (unknown.length ? `${unknown.length} dependency${unknown.length === 1 ? "" : "ies"} need review.` : "");
  const detail = blocked || `${missing.length} asset${missing.length === 1 ? "" : "s"} missing. ${suffix}`;
  setMessage(`${detail}${diagnostics ? ` ${diagnostics}` : ""}`, blocked ? "error" : "warn");
  prepare.hidden = Boolean(blocked) || !missing.length;
  unknown.slice(0, 12).forEach(({ filename, classType, reason }) => {
    const row = document.createElement("li");
    row.textContent = `${filename || classType || "Workflow dependency"} · ${reason}`;
    list.append(row);
  });
}

async function promptGraph() {
  if (typeof app.graphToPrompt !== "function") {
    throw new Error("This ComfyUI build does not expose graph-to-prompt conversion.");
  }
  const result = await app.graphToPrompt();
  const prompt = result?.output || result?.prompt || result;
  if (!prompt || typeof prompt !== "object" || Array.isArray(prompt)) {
    throw new Error("The current canvas could not be converted to an API workflow.");
  }
  return prompt;
}

async function requestPlan(showBusy = true, automatic = false) {
  if (requestInFlight) return null;
  requestInFlight = true;
  const requestSignature = graphSignature();
  if (showBusy) setMessage("Checking this workflow’s required assets…", "busy");
  try {
    const response = await fetch(PLAN_URL, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ prompt: await promptGraph() }),
    });
    const data = await response.json().catch(() => ({}));
    if (!response.ok) throw new Error(data?.error || data?.detail || `Request failed (${response.status})`);
    if (graphSignature() !== requestSignature) return null;
    if (Array.isArray(data?.missing) && data.missing.length || data?.unsuitableReason || data?.unknownDependencies?.length) openPanel(false);
    setPlan(data, automatic);
    return data;
  } finally {
    requestInFlight = false;
    if (graphSignature() !== requestSignature) scheduleDetection();
  }
}

async function prepareAssets() {
  const button = panel?.querySelector("[data-ai-station-prepare]");
  if (!button || button.disabled || requestInFlight) return;
  requestInFlight = true;
  button.disabled = true;
  const requestSignature = graphSignature();
  setMessage("Preparing required assets…", "busy");
  try {
    const response = await fetch(PREPARE_URL, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ prompt: await promptGraph() }),
    });
    const data = await response.json().catch(() => ({}));
    if (!response.ok) throw new Error(data?.error || data?.detail || `Preparation failed (${response.status})`);
    if (graphSignature() !== requestSignature) {
      setMessage("The workflow changed while assets were being prepared. Check the current workflow again.", "error");
      return;
    }
    setPlan(data);
    const status = data?.status || data?.state;
    if (status && status !== "ready" && status !== "complete" && status !== "completed") {
      setMessage(`Preparation status: ${status}. Check again before running.`, "busy");
    } else if (!Array.isArray(data?.missing) || data.missing.length === 0) {
      if (typeof app.refreshComboInNodes === "function") {
        await app.refreshComboInNodes();
      }
      if (typeof app.queuePrompt === "function" && graphSignature() === requestSignature) {
        setMessage("Assets are ready. Starting the workflow…", "ok");
        await app.queuePrompt();
      } else {
        setMessage("Required assets are ready. Use ComfyUI’s Queue button to run the workflow.", "ok");
      }
    }
  } catch (error) {
    setMessage(error?.message || "Asset preparation failed.", "error");
  } finally {
    button.disabled = false;
    requestInFlight = false;
    if (graphSignature() !== requestSignature) {
      lastSignature = "";
      scheduleDetection();
    }
  }
}

function buildPanel() {
  panel = document.createElement("section");
  panel.className = "ai-station-assets-panel";
  panel.setAttribute("aria-label", "Workflow assets");
  panel.innerHTML = `
    <div class="ai-station-assets-heading"><strong>Workflow assets</strong><button type="button" data-ai-station-close aria-label="Close">×</button></div>
    <div data-ai-station-message role="status">Choose a workflow to check its required assets.</div>
    <ul data-ai-station-list></ul>
    <div class="ai-station-assets-actions">
      <button type="button" data-ai-station-check>Check workflow</button>
      <button type="button" data-ai-station-prepare hidden>Prepare and run</button>
    </div>`;
  document.body.append(panel);
  panel.querySelector("[data-ai-station-close]").onclick = () => {
    manualOpen = false;
    panel.remove();
  };
  panel.querySelector("[data-ai-station-check]").onclick = () => requestPlan().catch((error) => setMessage(error.message, "error"));
  panel.querySelector("[data-ai-station-prepare]").onclick = () => prepareAssets();
  return panel;
}

function openPanel(manual = true) {
  if (manual) manualOpen = true;
  if (!panel || !panel.isConnected) buildPanel();
  panel.hidden = false;
  return panel;
}

function scheduleDetection() {
  clearTimeout(planTimer);
  const signature = graphSignature();
  if (!signature || signature === lastSignature) return;
  lastSignature = signature;
  planTimer = setTimeout(() => {
    requestPlan(false, true).catch((error) => {
      openPanel(false);
      setMessage(error.message, "error");
    });
  }, 500);
}

app.registerExtension({
  name: EXTENSION_NAME,
  async setup() {
    const style = document.createElement("style");
    style.textContent = `.ai-station-assets-panel{position:fixed;right:18px;top:70px;z-index:1000;width:360px;padding:14px;border:1px solid var(--border-color,#444);border-radius:8px;background:var(--comfy-menu-bg,#222);color:var(--fg-color,#eee);box-shadow:0 8px 28px #0008}.ai-station-assets-heading{display:flex;justify-content:space-between;align-items:center;margin-bottom:8px}.ai-station-assets-heading button{background:none;border:0;color:inherit;font-size:20px}.ai-station-assets-panel[data-tone=ok]{border-color:#4caf50}.ai-station-assets-panel[data-tone=warn]{border-color:#d39e00}.ai-station-assets-panel[data-tone=error]{border-color:#d9534f}.ai-station-assets-panel ul{max-height:180px;overflow:auto;margin:8px 0;padding-left:20px}.ai-station-assets-actions{display:flex;gap:8px;flex-wrap:wrap}.ai-station-assets-actions button{padding:6px 9px}`;
    document.head.append(style);
    scheduleDetection();
  },
  commands: [{
      id: "ai-station.workflow-assets",
      label: "Workflow assets",
      function: () => {
        manualOpen = true;
        openPanel(true);
        requestPlan(true, false).catch((error) => setMessage(error.message, "error"));
      },
  }],
  menuCommands: [{ path: ["Extensions", "AI Station"], commands: ["ai-station.workflow-assets"] }],
  afterConfigureGraph() { scheduleDetection(); },
  loadedGraphNode() { scheduleDetection(); },
});
