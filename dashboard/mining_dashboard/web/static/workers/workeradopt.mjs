// Click-to-adopt (#893): the form shown in Worker Inspect for a rig that isn't yet a write
// target. Prefilled with the worker's OBSERVED IP (proxy-reported — a #122 miner-advertised value,
// so it's a PREFILL only; the operator confirms or edits it before anything is sent), a default
// control port, and a token the operator must type. Submitting rides the SAME control-channel
// config path (GET /api/config -> POST preview -> POST commit) the Configuration view uses for any
// other edit — no new write endpoint. The host (pithead's control_worker_append) is what actually
// authorizes the write: an append-only change past its SSRF floor, previewed with a warning and
// committed only with the typed APPLY (#2641). This builds the proposal, shows the host's warning,
// and sends the operator's confirmation.
//
// The worker reader reopens the directory-mounted config and credential map on every probe, so an
// applied append becomes visible on the next worker poll without restarting the dashboard.

import { Component, html } from "../app/preact.mjs";
import { pollResult } from "../config/configview.mjs";
import {
  controlCommitResult,
  controlFetch,
  requirePreviewResponse,
  tracked,
} from "../config/controlclient.mjs";
import {
  buildAdoptedConfig,
  DEFAULT_API_PORT,
  DEFAULT_CONTROL_PORT,
  hostIsInternal,
  isValidRigId,
  validateAdoptFields,
} from "./workeradoptlogic.mjs";

const CONTROL_HEADERS = { "Content-Type": "application/json", "X-Pithead-Control": "1" };

export class AdoptRigForm extends Component {
  constructor(props) {
    super(props);
    this.state = {
      host: props.ip || "",
      rigId: isValidRigId(props.rigId) ? props.rigId.trim() : "",
      apiPort: DEFAULT_API_PORT,
      controlPort: DEFAULT_CONTROL_PORT,
      token: "",
      busy: false,
      result: null,
      preview: null,
      confirmText: "",
    };
    this.adopt = tracked(this.adopt.bind(this));
    this.confirm = tracked(this.confirm.bind(this));
  }

  async adopt() {
    const { host, apiPort, controlPort, token, rigId } = this.state;
    const validation = validateAdoptFields(host, apiPort, controlPort, token, rigId);
    if (validation) {
      this.setState({ result: { status: "error", error: validation } });
      return;
    }
    this.setState({ busy: true, result: null, preview: null, confirmText: "" });
    try {
      const cfgRes = await controlFetch("/api/config");
      await requirePreviewResponse(cfgRes);
      const liveConfig = await cfgRes.json();
      if (hostIsInternal(host, liveConfig?.network?.subnet)) {
        this.setState({
          busy: false,
          result: {
            status: "error",
            error:
              "That address resolves inside this stack's own network — a rig's control address must be a distinct machine on your LAN.",
          },
        });
        return;
      }
      const proposed = buildAdoptedConfig(
        liveConfig,
        this.props.name,
        host,
        apiPort,
        controlPort,
        token,
        rigId,
      );
      const res = await controlFetch("/api/control/preview", {
        method: "POST",
        headers: CONTROL_HEADERS,
        body: JSON.stringify({ config: proposed }),
      });
      await requirePreviewResponse(res);
      let out = await res.json();
      if (out.status === "pending") out = { id: out.id, ...(await pollResult(out.id)) };
      if (out.status === "rejected") {
        this.setState({ busy: false, result: out });
        return;
      }
      // The adopt row is the only change the operator reviews here. Anything else flagged
      // disruptive means the proposal carried more than the new descriptor: refuse rather than
      // asking for APPLY on a change no one sees.
      const reviewed = (out.changes || []).filter((c) => c.flag === "DEST" || c.flag === "CONFIRM");
      if (reviewed.some((c) => c.key !== "workers.list")) {
        this.setState({
          busy: false,
          result: { status: "error", error: "Unexpected change — nothing was applied." },
        });
        return;
      }
      this.setState({ busy: false, preview: out });
    } catch (e) {
      this.setState({ busy: false, result: { status: "error", error: String(e) } });
    }
  }

  async confirm() {
    const { preview, confirmText } = this.state;
    this.setState({ busy: true });
    try {
      const res = await controlFetch("/api/control/commit", {
        method: "POST",
        headers: CONTROL_HEADERS,
        body: JSON.stringify({ id: preview.id, confirm: confirmText }),
      });
      await requirePreviewResponse(res);
      const committed = await controlCommitResult(res, preview.id, pollResult);
      this.setState({ busy: false, preview: null, confirmText: "", result: committed });
      if (committed.status === "applied" && this.props.onAdopted) this.props.onAdopted();
    } catch (e) {
      this.setState({ busy: false, preview: null, result: { status: "error", error: String(e) } });
    }
  }

  render() {
    const { host, apiPort, controlPort, token, rigId, busy, result, preview, confirmText } =
      this.state;
    if (this.props.localMiner) {
      return html`<p class="text-muted text-small">This is the built-in miner on this machine. The dashboard reads it over loopback, so it is not adopted or edited here.</p>`;
    }
    return html`
      <div class="adopt-rig">
        <p class="text-muted text-xs">
          Set up remote control for this rig: confirm its control address (prefilled from what the
          proxy observed — verify it before sending), then add its control token. This writes
          workers.list[] through the same control channel the Configuration view uses; you confirm
          it by typing APPLY.
        </p>
        <label class="config-field">
          <span class="config-field-name">host</span>
          <input type="text" disabled=${busy || !!preview} value=${host} placeholder="e.g. 192.168.1.10"
              onInput=${(e) => this.setState({ host: e.target.value })} />
        </label>
        <label class="config-field">
          <span class="config-field-name">api_port</span>
          <input type="number" disabled=${busy || !!preview} value=${apiPort}
              onInput=${(e) => this.setState({ apiPort: e.target.value })} />
        </label>
        <label class="config-field">
          <span class="config-field-name">control_port</span>
          <input type="number" disabled=${busy || !!preview} value=${controlPort}
              onInput=${(e) => this.setState({ controlPort: e.target.value })} />
        </label>
        <label class="config-field">
          <span class="config-field-name">token</span>
          <input type="password" disabled=${busy || !!preview} value=${token} placeholder="the rig's control token"
              onInput=${(e) => this.setState({ token: e.target.value })} />
        </label>
        ${
          this.props.rigId
            ? html`
          <label class="config-field">
            <span class="config-field-name">rig_id</span>
            <input type="text" disabled=${busy || !!preview} value=${rigId}
                placeholder="the rig's identity id, from its feed"
                onInput=${(e) => this.setState({ rigId: e.target.value })} />
          </label>`
            : null
        }
        ${
          preview
            ? html`<${AdoptConfirm} preview=${preview} confirmText=${confirmText} busy=${busy}
                  onConfirmText=${(t) => this.setState({ confirmText: t })}
                  onConfirm=${() => this.confirm()}
                  onCancel=${() => this.setState({ preview: null, confirmText: "" })} />`
            : html`<div class="mt-1">
                <button class="btn btn-primary" disabled=${busy} onClick=${() => this.adopt()}>${
                  busy ? "Adopting…" : "Adopt this rig"
                }</button>
              </div>`
        }
        ${result ? html`<${AdoptStatus} result=${result} />` : null}
      </div>`;
  }
}

// The host's own warning for the adopt row (what the dashboard will trust, and what it cannot undo
// from here), then the typed APPLY the gate requires.
function AdoptConfirm({ preview, confirmText, busy, onConfirmText, onConfirm, onCancel }) {
  return html`<div class="mt-1">
    ${(preview.changes || []).map((c) => html`<p class="text-small status-bad">${c.msg}</p>`)}
    <label class="config-confirm-type">Type <code>APPLY</code> to adopt this rig:
        <input type="text" disabled=${busy} value=${confirmText}
            onInput=${(e) => onConfirmText(e.target.value)} /></label>
    <div class="mt-1">
      <button class="btn btn-primary" disabled=${busy || confirmText !== "APPLY"} onClick=${onConfirm}>${
        busy ? "Adopting…" : "Confirm"
      }</button>
      <button class="btn" disabled=${busy} onClick=${onCancel}>Cancel</button>
    </div>
  </div>`;
}

function AdoptStatus({ result }) {
  if (result.status === "applied") {
    return html`<p class="text-small mt-1 status-ok">
      Saved to config.json. The dashboard will use the adopted rig on its next worker poll.
    </p>`;
  }
  return html`<p class="text-small mt-1 status-bad">${result.error || result.status}</p>`;
}
