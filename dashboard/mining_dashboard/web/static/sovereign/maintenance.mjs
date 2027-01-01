import { Component, html } from "../app/preact.mjs";
import { doctorSummary, groupDoctorRows, runDiag } from "../system/diagview.mjs";
import { DEFAULT_HOURS, downloadBundle, runSupportBundle } from "../system/supportbundle.mjs";

export class Maintenance extends Component {
  constructor(props) {
    super(props);
    this.state = {
      waiting: null,
      healthError: "",
      bundleError: "",
      report: null,
      bundle: null,
      reviewed: false,
    };
  }
  async runHealth() {
    if (!this.props.state?.control_enabled || this.state.waiting) return;
    this.setState({ waiting: "health", healthError: "", report: null });
    try {
      const result = await runDiag("diag-doctor", {}, "the health check");
      if (!result.doctor || typeof result.doctor !== "object" || Array.isArray(result.doctor))
        throw new Error(result.error || "The host returned no report.");
      this.setState({ report: { doctor: result.doctor, ts: result.ts } });
    } catch (error) {
      this.setState({ healthError: error.message });
    } finally {
      this.setState({ waiting: null });
    }
  }
  async prepare() {
    if (this.state.waiting) return;
    this.setState({ waiting: "bundle", bundleError: "", bundle: null, reviewed: false });
    try {
      const result = await runSupportBundle({ hours: DEFAULT_HOURS });
      if (result.status !== "applied")
        throw new Error(result.error || "The host did not complete the bundle.");
      this.setState({ bundle: result });
    } catch (error) {
      this.setState({ bundleError: error.message });
    } finally {
      this.setState({ waiting: null });
    }
  }
  async download() {
    const { bundle, reviewed, waiting } = this.state;
    if (!reviewed || !bundle || waiting) return;
    this.setState({ waiting: "download", bundleError: "" });
    try {
      await downloadBundle(bundle.id, bundle.archive);
    } catch (error) {
      this.setState({ bundleError: error.message });
    } finally {
      this.setState({ waiting: null });
    }
  }
  render({ state }, { waiting, healthError, bundleError, report, bundle, reviewed }) {
    const enabled = !!state?.control_enabled;
    const groups = report ? groupDoctorRows(report.doctor) : null;
    const sections = groups
      ? [...groups.services, { name: "Machine checks", checks: groups.machine }].filter(
          (group) => group.checks.length,
        )
      : [];
    return html`<div>
      <p>Read-only health checks and a redacted support bundle. Neither restarts services.</p>
      ${!enabled ? html`<p class="notice">The health check needs the settings editor. Without it, run <code>./pithead doctor</code> on the host. The support bundle works either way.</p>` : null}
      <button type="button" disabled=${!enabled || !!waiting} onClick=${() => this.runHealth()}>Run health check</button>${" "}
      <button type="button" disabled=${!!waiting} onClick=${() => this.prepare()}>Prepare support bundle</button>
      ${waiting === "health" ? html`<p role="status">Waiting for the host. The health check may be queued or running.</p>` : null}
      ${waiting === "bundle" ? html`<p role="status">Waiting for the host. Collecting a support bundle can take a few minutes.</p>` : null}
      ${healthError ? html`<p role="alert">${healthError}</p>` : null}
      ${bundleError ? html`<p role="alert">${bundleError}</p>` : null}
      ${
        report
          ? html`<section class="panel" aria-label="Health report">
        <h4>Health report</h4><p>${doctorSummary(report.doctor) || "Summary not reported"}</p>
        <p>Report time: ${Number.isFinite(report.ts) ? new Date(report.ts * 1000).toISOString() : "not reported"}</p>
        ${sections.map((group) => html`<details><summary>${group.name}</summary><ul>${group.checks.map((row) => html`<li><strong>${row.status || "unknown"}</strong> — ${row.message}</li>`)}</ul></details>`)}
        ${!sections.length ? html`<p>No checks were reported.</p>` : null}
      </section>`
          : html`<p>No health report to show.</p>`
      }
      ${
        bundle
          ? html`<section class="panel" aria-label="Review support bundle">
        <h4>Review identifiers before download</h4>
        <p>The bundle is one zip of system and service logs from the last ${DEFAULT_HOURS} hours or less, with health, version and configuration snapshots. On an appliance it also holds mining history, the audit log, network details, Tor guard and circuit data, and saved support files, some older than that. The host removes the passwords, wallet addresses, tokens and onion addresses it recognizes. Other identifiers can remain, such as Tari addresses, secrets written in other formats, IP addresses, hostnames, and rig and account names. Open the zip and check it before you share it.</p>
        <label class="review-label"><input type="checkbox" checked=${reviewed} onChange=${(event) => this.setState({ reviewed: event.target.checked })} />I will check the bundle for identifiers before sharing it.</label>
        <button type="button" disabled=${!reviewed || !!waiting} onClick=${() => this.download()}>Download support bundle</button>
      </section>`
          : null
      }
      <${ServerHealth} state=${state} />
      <section class="panel"><h4>Help with mining</h4>
        <p><strong>Waiting to mine.</strong> Observed: node sync progress on Overview. A possible explanation is that mining waits for sync; it does not establish a fault. <a href="?page=overview">Overview</a> · <a href="?page=settings&advanced=node-and-network">Node settings</a></p>
        <p><strong>Hashrate dropped.</strong> Observed: the rig list and its last reports. A possible explanation is an offline rig; a missing sample is not zero hashrate. <a href="?page=machines">Machines</a></p>
        <p><strong>No payouts.</strong> Observed: recorded payouts on Earnings and shares found on Overview. A possible explanation is that no qualifying share is in the window; a share does not guarantee a payout. <a href="?page=earnings">Earnings</a> · <a href="?page=overview">Overview</a></p>
        <p><strong>Connecting a wallet.</strong> Mining pays the payout address in the configuration, and your wallet app holds its keys. Never enter a spend key or seed phrase here. <a href="?page=settings&advanced=payout">Payout settings</a></p>
        <p>P2Pool console diagnostics are not available in this view. For anything the reports do not cover, contact <a href="https://github.com/p2pool-starter-stack/pithead/issues">project support</a>. Its issue tracker is public, so check everything you attach.</p>
      </section>
    </div>`;
  }
}

const GIB = 1024 ** 3;
const gib = (bytes) => (bytes / GIB).toFixed(1);
const used = (value) => `${gib(value.used)} / ${gib(value.total)} GiB`;
const RESOURCES = [
  ["cpu", "CPU usage", (value) => `${value.toFixed(1)}%`],
  ["load", "Load averages (1, 5, 15 min)", (value) => value.join(", ")],
  [
    "memory",
    "RAM used / total",
    (value) => `${used(value)}, ${gib(value.available)} GiB available`,
  ],
  ["swap", "Swap used / total", used],
  ["filesystem", "Data disk used / total", used],
  ["hugepages", "HugePages used / total", (value) => `${value.used} / ${value.total} pages`],
  ["temperature", "Temperature", (value) => `${value} °C`],
];
const OUTLOOK = {
  estimated: (outlook) =>
    `Estimate: about ${Math.floor(outlook.days_remaining)} days of disk left at the recent growth of ${gib(outlook.growth_bytes_per_day)} GiB a day`,
  no_growth: () => "No disk growth measured",
  insufficient_history: () => "Not enough history for an estimate",
};

function reading(resource, format) {
  if (resource?.state !== "available")
    return `Unavailable${resource?.reason ? ` (${resource.reason.replaceAll("_", " ")})` : ""}`;
  return `${format(resource.value)} · measured ${Math.round(resource.age_seconds)} s ago`;
}

export function ServerHealth({ state }) {
  const resources = state?.host_resources || {};
  const outlook = resources.capacity_outlook;
  const facts = [
    ...RESOURCES.map(([key, label, format]) => [label, reading(resources[key], format)]),
    ["Disk outlook", OUTLOOK[outlook?.state]?.(outlook) || "Unavailable"],
    ["Server uptime", "Not reported"],
    ["Pithead version", state?.version?.text || "Not reported"],
    [
      "Database",
      state?.db_healthy === true
        ? "Writable"
        : state?.db_healthy === false
          ? "Needs attention"
          : "Not reported",
    ],
    ["Snapshot time", state?.last_update || "Not reported"],
  ];
  const pressure = state?.system?.mem?.level === "high" || state?.system?.disk?.level === "high";
  return html`<section class="panel" aria-label="Server health"><h4>Server health</h4>
    <p>This is the Pithead server, not your rigs. A server without a local miner can still be healthy. <a href="?page=machines">Rigs are on Machines</a>.</p>
    ${pressure || state?.db_healthy === false ? html`<p class="notice">Memory, disk or database needs attention. Run the health check above, then review <a href="?page=settings&advanced=node-and-network">node and storage settings</a>.</p>` : null}
    <dl class="facts">${facts.map(([label, data]) => html`<div><dt>${label}</dt><dd>${data}</dd></div>`)}</dl>
  </section>`;
}
