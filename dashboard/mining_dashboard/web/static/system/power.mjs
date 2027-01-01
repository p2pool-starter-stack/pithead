import { holdWhile } from "../app/freshness.mjs";
import { Component, html } from "../app/preact.mjs";
import {
  controlBusy,
  controlFetch,
  requirePreviewResponse,
  watchControl,
} from "../config/controlclient.mjs";
import { waitForDashboard } from "./osreboot.mjs";

const POLL_MS = 2000;
const RECONNECT_MAX = 900;
const GONE_MAX = 5;
export const BACK_KEY = "pitheadPowerBack";
const LOCKED = ["sending", "rebooting", "shut-down", "unconfirmed"];

const ACTIONS = {
  "power-reboot": {
    word: "REBOOT",
    accepted: "rebooting",
    label: "Reboot machine",
    warning: "Mining pauses until the machine is back.",
  },
  "power-shutdown": {
    word: "SHUTDOWN",
    accepted: "shutting-down",
    label: "Shut down machine",
    warning:
      "The machine will turn off and will not come back until someone presses its power button. Mining and payouts stop.",
  },
};

const STEP_BLOCKS = {
  downloading: "An OS update download is in progress.",
  installing: "An OS update is installing.",
  "reboot-pending": "An installed update is waiting for its reboot.",
};

export function powerBlockReason(os, updatePhase) {
  if (["checking", "downloading", "verifying", "installing"].includes(updatePhase))
    return "An OS update request is in progress.";
  if (controlBusy()) return "Another control request is in progress.";
  return STEP_BLOCKS[os.step] || "";
}

export const powerOffered = (os, updatePhase) =>
  os.step !== "verifying" && !["error", "rebooting", "slot-verifying"].includes(updatePhase);

export async function powerAction(action, confirm) {
  const res = await controlFetch("/api/control/power", {
    method: "POST",
    headers: { "Content-Type": "application/json", "X-Pithead-Control": "1" },
    body: JSON.stringify({ action, confirm }),
  });
  await requirePreviewResponse(res);
  return (await res.json()).id;
}

const markBack = () => {
  try {
    sessionStorage.setItem(BACK_KEY, "1");
  } catch {}
};

export function PowerBackBanner() {
  let back = false;
  try {
    back = sessionStorage.getItem(BACK_KEY) === "1";
  } catch {}
  if (!back) return null;
  return html`<div class="disconnected-banner status-ok" role="status">
      The machine is back after the reboot.
      <button class="btn-toggle ml-2" onClick=${(e) => {
        try {
          sessionStorage.removeItem(BACK_KEY);
        } catch {}
        e.target.closest("div").style.display = "none";
      }}>Dismiss</button>
  </div>`;
}

export class PowerControl extends Component {
  constructor(props) {
    super(props);
    this.state = { phase: "idle", action: "", confirm: "", error: "" };
  }

  componentDidMount() {
    this.unwatch = watchControl(() => this.setState({}));
  }

  componentWillUnmount() {
    this.unwatch?.();
    this.props.lock(false);
    holdWhile(this, false);
  }

  move(patch) {
    if (patch.phase) {
      this.props.lock(LOCKED.includes(patch.phase));
      holdWhile(this, patch.phase === "sending" || patch.phase === "rebooting");
    }
    this.setState(patch);
  }

  fail(error) {
    this.move({ phase: "error", error: String((error && error.message) || error) });
  }

  choose(action) {
    this.move({ phase: "confirm", action, confirm: "", error: "" });
  }

  async order() {
    const { action, confirm, phase } = this.state;
    const { os } = this.props;
    const { word, accepted } = ACTIONS[action];
    if (phase !== "confirm" || confirm !== word) return;
    if (!powerOffered(os, this.props.phase) || powerBlockReason(os, this.props.phase)) return;
    const boot = os.boot_id;
    this.move({ phase: "sending", error: "" });
    let id;
    let out;
    let missed = 0;
    const gone = (lost) => {
      missed = lost ? missed + 1 : 0;
      return missed >= GONE_MAX;
    };
    try {
      id = await powerAction(action, confirm);
      out = await this.props.poll(id, null, RECONNECT_MAX, gone);
    } catch (error) {
      this.fail(error);
      return;
    }
    if (out && out.status !== accepted) {
      this.fail(out.error || "The host refused the request.");
      return;
    }
    if (action === "power-shutdown") {
      this.move({ phase: out ? "shut-down" : "unconfirmed" });
      return;
    }
    this.move({ phase: "rebooting" });
    await this.reconnect(boot, id);
  }

  async reconnect(boot, id) {
    let waiting = true;
    const back = async (res) => {
      const os = (await res.json()).os_update;
      if (os && os.boot_id && os.boot_id !== boot) {
        markBack();
        return true;
      }
      const answer = await fetch(`/api/control/result?id=${encodeURIComponent(id)}`);
      const out = await answer.json();
      if (out.status === "failed" || out.status === "rejected") {
        waiting = false;
        this.fail(out.error || "The host could not reboot the machine.");
      }
      return false;
    };
    const returned = await waitForDashboard(() => waiting, POLL_MS, RECONNECT_MAX, back);
    if (!returned && waiting)
      this.fail("The dashboard has not come back. Check the machine before trying again.");
  }

  buttons(reason) {
    return html`<div class="config-modal-actions">
          ${Object.entries(ACTIONS).map(
            ([action, { label }]) =>
              html`<button class="btn-toggle" disabled=${!!reason}
                  onClick=${() => this.choose(action)}>${label}</button>`,
          )}
      </div>
      ${reason ? html`<p class="text-muted">Reboot and shutdown are unavailable: ${reason}</p>` : null}`;
  }

  confirmPane() {
    const { action, confirm } = this.state;
    const { word, label, warning } = ACTIONS[action];
    const { os, phase: update } = this.props;
    const reason = powerOffered(os, update)
      ? powerBlockReason(os, update)
      : "An OS update is in progress.";
    return html`<p>${warning}</p>
      ${reason ? html`<p class="text-muted">Unavailable: ${reason}</p>` : null}
      <label class="config-confirm-type">Type <code>${word}</code> to confirm:
          <input type="text" value=${confirm}
              onInput=${(e) => this.setState({ confirm: e.target.value })} /></label>
      <div class="config-modal-actions">
          <button class="btn-toggle" onClick=${() => this.move({ phase: "idle" })}>Cancel</button>
          <button class="btn-toggle active" disabled=${confirm !== word || !!reason}
              onClick=${() => this.order()}>${label} now</button>
      </div>`;
  }

  render() {
    const { os, children } = this.props;
    const { phase, error } = this.state;
    if (phase === "confirm") return this.confirmPane();
    if (phase === "sending") return this.buttons("A power request is in progress.");
    if (phase === "rebooting")
      return html`<p role="status">Restarting the machine — this page reloads when it is back.
          Leave it open.</p>`;
    if (phase === "shut-down")
      return html`<p role="status">The machine has shut down. It stays off until you press the power button.</p>`;
    if (phase === "unconfirmed")
      return html`<p role="status">The dashboard stopped answering before the host confirmed the shutdown.
          Check the machine: once it is off, it stays off until you press the power button.</p>`;
    if (phase === "error")
      return html`<p class="status-bad" role="alert">${error}</p>
          <div class="config-modal-actions">
              <button class="btn-toggle" onClick=${() => this.move({ phase: "idle" })}>Back</button>
          </div>`;
    const offered = powerOffered(os, this.props.phase);
    return html`${children}${offered ? this.buttons(powerBlockReason(os, this.props.phase)) : null}`;
  }
}
