import { Component, html } from "../app/preact.mjs";
import { pathGet } from "../config/configsync.mjs";
import { UpgradeControl } from "../config/configview.mjs";
import { controlFetch, requirePreviewResponse } from "../config/controlclient.mjs";
import { BackupPanel } from "../system/backupview.mjs";
import { OsUpdateControl, OsVerdictBanner } from "../system/osupdate.mjs";

const PAYOUTS = [
  ["Monero", "monero.wallet_address"],
  ["Tari", "tari.wallet_address"],
];

export function maskAddress(value) {
  if (typeof value !== "string" || !value || /^your_/i.test(value)) return "Not set";
  return value.length > 16 ? `${value.slice(0, 8)}…${value.slice(-8)}` : value;
}

class PayoutAddresses extends Component {
  state = { config: null, failed: false };
  componentDidMount() {
    return this.load();
  }
  async load() {
    try {
      const res = await controlFetch("/api/config");
      await requirePreviewResponse(res);
      this.setState({ config: await res.json() });
    } catch {
      this.setState({ failed: true });
    }
  }
  render() {
    const { config, failed } = this.state;
    if (failed) return html`<p role="alert">The payout addresses are unavailable.</p>`;
    if (!config) return html`<p role="status">Reading the payout addresses…</p>`;
    return html`<dl>${PAYOUTS.map(
      ([chain, key]) => html`<dt>${chain}</dt>
        <dd><code>${maskAddress(pathGet(config, key))}</code></dd>`,
    )}</dl>`;
  }
}

export function PayoutCard({ writable, active }) {
  return html`<section class="panel" aria-labelledby="payout-title">
    <h2 id="payout-title">Where you get paid</h2>
    ${
      writable && active
        ? html`<${PayoutAddresses} />`
        : html`<p class="muted">The payout addresses need an active session on a controllable host.</p>`
    }
    <p class="muted">A view key cannot spend. Pithead never asks for a seed or a spend key.</p>
    <p><a href="?page=settings&advanced=payout">Advanced: Payout</a></p>
  </section>`;
}

export function UpdatesCard({ state, active }) {
  const appliance = !!state?.os_update;
  const enabled = state?.control_enabled === true;
  const available = !!state?.update?.available;
  return html`<section class="panel" aria-labelledby="updates-title">
    <h2 id="updates-title">Updates</h2>
    <p>
      ${
        available
          ? `Pithead ${state.update.latest} is available.`
          : "No update is reported. This does not confirm that this release is the newest."
      }
    </p>
    ${
      appliance
        ? html`<${OsVerdictBanner} os=${state.os_update} />
          <${OsUpdateControl} os=${state.os_update} update=${state.update} version=${state.version}
            enabled=${enabled} active=${active} label="Update Pithead" />`
        : html`<${UpgradeControl} update=${state?.update} enabled=${enabled} active=${active}
          label="Update Pithead" />`
    }
    ${
      available && !enabled
        ? html`<p class="muted">Updating from here needs the host control channel.</p>`
        : null
    }
    <p>
      <a href="?page=settings&advanced=update-details">Advanced: Update details</a> ·
      <a href="?page=machines">Rig updates are on Machines</a>
    </p>
  </section>`;
}

export function BackupCard({ state, active }) {
  return html`<section class="panel" aria-label="Backup">
    ${
      state
        ? html`<${BackupPanel} enabled=${state.control_enabled === true}
          appliance=${!!state.os_update} active=${active} />`
        : html`<h2>Backup</h2><p class="muted">Waiting for the host's first reading.</p>`
    }
  </section>`;
}
