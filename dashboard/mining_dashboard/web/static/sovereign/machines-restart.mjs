import { Component, html } from "../app/preact.mjs";
import { controlFetch, staleError } from "../config/controlclient.mjs";
import { CONTROL_HEADERS, pollWorkerResult, StatusLine } from "../workers/workerupgrade.mjs";

const RESTART_POLL_MAX = 150;

export class RigRestart extends Component {
  constructor(props) {
    super(props);
    this.state = { armed: false, busy: false, result: null };
  }

  async restart() {
    this.setState({ armed: false, busy: true, result: { status: "running" } });
    let out;
    try {
      const res = await controlFetch("/api/control/worker-restart", {
        method: "POST",
        headers: CONTROL_HEADERS,
        body: JSON.stringify({ worker: this.props.name }),
      });
      if (res.status === 401 || res.status === 403) throw staleError();
      out = await res.json();
      if (res.status === 202 && out.id) out = await pollWorkerResult(out.id, RESTART_POLL_MAX);
      else if (!res.ok) out = { status: "rejected", error: out.error || `HTTP ${res.status}` };
    } catch (e) {
      out = { status: "error", error: String(e) };
    }
    this.setState({ busy: false, result: out });
    this.props.onDone?.(out);
  }

  render() {
    const { canEdit, supported } = this.props;
    const { armed, busy, result } = this.state;
    if (!supported && !busy && !result) return null;
    return html`<h3>Restart</h3>
      <p>Restarts this rig's miner. It stops hashing for about a minute while it comes back.</p>
      ${
        busy
          ? html`<p role="status">Restarting — waiting for the rig to report hashrate again…</p>`
          : armed && supported
            ? html`<button type="button" disabled=${!canEdit} onClick=${() => this.restart()}>Confirm restart</button>
              <button type="button" onClick=${() => this.setState({ armed: false })}>Cancel</button>`
            : supported &&
              html`<button type="button" disabled=${!canEdit} onClick=${() => this.setState({ armed: true, result: null })}>Restart rig…</button>`
      }
      <${StatusLine} result=${result} />`;
  }
}
