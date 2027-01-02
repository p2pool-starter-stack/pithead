import assert from "node:assert/strict";
import { test } from "node:test";
import { html } from "../../../mining_dashboard/web/static/app/preact.mjs";
import { detailSnapshot } from "../../../mining_dashboard/web/static/workers/workerlogic.mjs";
import { earningsWording } from "../../../mining_dashboard/web/static/sovereign/earnings-control.mjs";
import { ConnectCard, MachinesPage } from "../../../mining_dashboard/web/static/sovereign/machines.mjs";
import { RigInspector } from "../../../mining_dashboard/web/static/sovereign/machines-inspector.mjs";
import { destinationRow, findRig, localMinerAvailable, rigHealth, rigRows, rigSettings, rigSummary, rigView } from "../../../mining_dashboard/web/static/sovereign/machines-model.mjs";
import { rigFleet } from "../fixtures/rigs.mjs";
import { render, renderToString } from "../helpers/render.mjs";

const platforms = {
  appliance: { control_enabled: true, os_update: {} },
  "diy-login": { control_enabled: true, os_update: null },
  "diy-readonly": { control_enabled: false, os_update: null },
};

const rig = (extra) => ({ name: "a", status: "online", adopted: true, ...extra });
const view = (extra) => {
  const { status, note, attention, oneMinute, tenMinute, reporting } = rigView(rig(extra));
  return [status, note, attention, oneMinute, tenMinute, reporting];
};

test("rig cells read the merged 1m and 10m rates and never show a false zero", () => {
  assert.deepEqual(view({ rate_1m: 2500, rate_10m: 2400 }), ["Mining", null, false, "2.50 kH/s", "2.40 kH/s", true]);
  assert.deepEqual(view({ rate_1m: 0, rate_10m: 2400 }), ["Mining", null, false, "—", "2.40 kH/s", true]);
  assert.deepEqual(view({ rate_1m: null, rate_10m: 2400 }), ["Mining", null, false, "—", "2.40 kH/s", true]);
  assert.deepEqual(view({ rate_1m: 0, rate_10m: 0 }), ["Mining", null, true, "0.00 H/s", "0.00 H/s", false]);
  assert.deepEqual(view({ rate_1m: null, rate_10m: null }), ["Mining", "Hashrate unavailable", true, "Unavailable", "Unavailable", false]);
  assert.deepEqual(view({ status: "offline", rate_1m: null }), ["Offline", null, true, "—", "—", false]);
  assert.equal(rigView(rig({ rate_1m: 2500, adopted: false })).note, "unmanaged");
  const behind = rigView(rig({ rate_1m: 2500, rigforge: { version: "0.9.0" }, rigforge_update: { available: true, latest: "1.0.0" } }));
  assert.deepEqual([behind.status, behind.attention, behind.version, behind.latest], ["Behind", true, "0.9.0", "1.0.0"]);
});

test("each rate source case renders from the server's merged pair", () => {
  const cases = {
    "proxy only": [{ rate_1m: 100, rate_10m: 200 }, "100.00 H/s", "200.00 H/s"],
    "rig only": [{ rate_1m: 300, rate_10m: 300 }, "300.00 H/s", "300.00 H/s"],
    "both fresh": [{ rate_1m: 300, rate_10m: 200 }, "300.00 H/s", "200.00 H/s"],
    "rig stale": [{ rate_1m: 100, rate_10m: 100, mining: { state: "unknown" } }, "100.00 H/s", "100.00 H/s"],
    neither: [{ rate_1m: null, rate_10m: null }, "Unavailable", "Unavailable"],
    offline: [{ status: "offline", rate_1m: null, rate_10m: null }, "—", "—"],
    "younger than the proxy window": [{ rate_1m: 100, rate_10m: 100 }, "100.00 H/s", "100.00 H/s"],
  };
  for (const [name, [input, one, ten]] of Object.entries(cases)) {
    const row = rigView(rig(input));
    assert.deepEqual([row.oneMinute, row.tenMinute], [one, ten], name);
  }
});

test("each Machines row shows its 1m and 10m rates", () => {
  const workers = [{ name: "a", status: "online", adopted: true, rate_1m: 100, rate_10m: 200 }];
  const out = render(MachinesPage, { state: { ...platforms["diy-login"], workers } });
  assert.match(out, /rig-window">1m<\/span>\s*100\.00 H\/s/);
  assert.match(out, /rig-window">10m<\/span>\s*200\.00 H\/s/);
});

test("a rig whose verdict says another pool is not mining here and keeps its state", () => {
  for (const [state, status] of [["on_backup", "On backup pool"], ["not_connected", "Not connected"]]) {
    const worker = rig({ rate_1m: 9000, rate_10m: 9000, mining: { state } });
    assert.deepEqual(view(worker), [status, null, true, "—", "—", false]);
    assert.equal(rigSummary([worker]), "0 of 1 mining");
  }
});

test("rigs order attention first then name, stable for duplicate names, with find and sort", () => {
  const workers = [
    { name: "zeta", status: "online", rate_1m: 10, adopted: true, marker: 0 },
    { name: "dup", status: "online", rate_1m: 30, adopted: true },
    { name: "alpha", status: "offline" },
    { name: "dup", status: "online", rate_1m: 20, adopted: true },
    { name: "beta", status: "online", rate_1m: 5, adopted: true, rigforge_update: { available: true } },
  ];
  assert.deepEqual(rigRows(workers).map((row) => [row.name, row.index]), [["alpha", 2], ["beta", 4], ["dup", 1], ["dup", 3], ["zeta", 0]]);
  assert.deepEqual(rigRows(workers, { sort: "hashrate" }).map((row) => row.index), [1, 3, 0, 4, 2]);
  assert.deepEqual(rigRows(workers, { find: " DU " }).map((row) => row.index), [1, 3]);
  assert.deepEqual(rigRows(null), []);
  assert.equal(rigSummary(workers), "4 of 5 mining");
  assert.equal(rigSummary([...workers, { name: "silent", status: "online", rate_1m: 0, adopted: true }]), "4 of 6 mining");
  assert.deepEqual(rigRows(workers).filter((row) => row.name === "dup").map((row) => row.key), ["0:dup", "1:dup"]);
  assert.equal(findRig(workers, "dup", 1), workers[3]);
  assert.equal(findRig([workers[3], workers[1]], "dup", 1), workers[1]);
  assert.equal(findRig(null, "dup", 0), undefined);
});

test("one copy carries the pool address and the password only when set", () => {
  assert.equal(rigSettings({ url: "stratum+tcp://pool.test:3333", password_set: true, password: "pw" }), "Pool: stratum+tcp://pool.test:3333\nPassword: pw");
  assert.equal(rigSettings({ url: "stratum+tcp://pool.test:3333", password_set: false, password: "" }), "Pool: stratum+tcp://pool.test:3333");
  assert.equal(rigSettings(null), null);
});

class Loaded extends ConnectCard {
  constructor(props) {
    super(props);
    this.state = { connection: props.connection, status: "" };
  }
}

test("the connect card shows the password in clear, one copy and TLS whenever the listener reports it", () => {
  const plain = render(Loaded, { connection: { url: "stratum+tcp://pool.test:3333", password_set: true, password: "pw" } });
  assert.match(plain, /<code>pw<\/code>/);
  assert.equal((plain.match(/<button/g) || []).length, 1);
  assert.match(plain, /Copy rig settings/);
  assert.doesNotMatch(plain, /Reveal|Hide|Copy password|fingerprint/);
  const tls = render(Loaded, { connection: { url: "stratum+ssl://pool.test:3333", password_set: false, tls: true, fingerprint: "AB:CD" } });
  assert.match(tls, /None set/);
  assert.match(tls, /Certificate fingerprint/);
  assert.match(tls, /AB:CD/);
  assert.match(render(Loaded, { connection: { url: "u", tls: true } }), /Unavailable: apply the configuration again/);
});

test("copy writes the pool address and password, and an expired session hides the password", async () => {
  const written = [];
  const original = Object.getOwnPropertyDescriptor(globalThis, "navigator");
  Object.defineProperty(globalThis, "navigator", { configurable: true, value: { clipboard: { writeText: async (text) => written.push(text) } } });
  try {
    const card = new Loaded({ connection: { url: "stratum+tcp://pool.test:3333", password_set: true, password: "pw" } });
    card.setState = (next) => Object.assign(card.state, next);
    await card.copy();
    assert.deepEqual(written, ["Pool: stratum+tcp://pool.test:3333\nPassword: pw"]);
    assert.equal(card.state.status, "Rig settings copied.");
    globalThis.navigator.clipboard.writeText = async () => { throw new Error("denied"); };
    await card.copy();
    assert.match(card.state.status, /Copy is unavailable/);
  } finally {
    if (original) Object.defineProperty(globalThis, "navigator", original);
    else delete globalThis.navigator;
  }
  const expired = render(Loaded, { writable: false, connection: { url: "u", password_set: true, password: "pw" } });
  assert.doesNotMatch(expired, /pw|Copy rig settings/);
  assert.match(expired, /Hidden until you sign in again/);
  assert.match(render(Loaded, { writable: false, connection: { url: "u", password_set: false } }), /Copy rig settings/);
});

test("platform fixtures: appliance offers Also mine on this box, DIY never, and no Update all control without a plan", () => {
  for (const [platform, extra] of Object.entries(platforms)) {
    const out = render(MachinesPage, { state: { ...extra, workers: rigFleet(2) } });
    assert.equal(/Also mine on this box/.test(out), platform === "appliance", platform);
    assert.equal(localMinerAvailable(extra), platform === "appliance");
    assert.doesNotMatch(out, /Update all/);
  }
  const disconnected = render(MachinesPage, { state: { ...platforms.appliance, workers: [] }, connected: false });
  assert.doesNotMatch(disconnected, /Also mine on this box/);
  assert.match(disconnected, /No rigs have connected yet/);
  assert.match(render(MachinesPage, { state: null }), /Waiting for rig data/);
});

test("2, 50 and 100 rig fixtures keep find, sort and columns inside Advanced", () => {
  for (const count of [2, 50, 100]) {
    const out = render(MachinesPage, { state: { ...platforms["diy-login"], workers: rigFleet(count) } });
    const [outside, rest] = out.split('<details class="list-advanced">');
    assert.ok(rest, `${count} rigs render the list Advanced section`);
    assert.doesNotMatch(outside, /<select|<input/);
    assert.match(rest.split("</details>")[0], /Find a rig.*Sort by.*Show shares and version/s);
    assert.equal((out.match(/class="rig-row/g) || []).length, count);
    assert.doesNotMatch(out, /rig-rate">0(\.00)? H\/s/);
  }
});

class Ready extends RigInspector {
  constructor(props) {
    super(props);
    Object.assign(this.state, { phase: "ready", detail: props.detail, editText: JSON.stringify(detailSnapshot(props.detail), null, 2) });
  }
}
const detail = (extra = {}) => ({
  control_enabled: true, editable: true, ip: null, writable_keys: ["DONATION"], last_applied: {}, rig_config: { DONATION: 1 },
  rigforge: { version: "0.9.0" }, rigforge_update: { available: true, latest: "1.0.0", url: "https://example.test/r" },
  hashrate_history: { hashrate: [{ x: 1000, y: 100 }, { x: 2000, y: 300 }, { x: 3000, y: 0 }], markers: [{ x: 1500 }] },
  history: [{ ts: 1 }], hashrate_by_config: [{ version: 1 }], ...extra,
});
const inspect = (extra = {}, worker = { name: "rig", status: "online", rate_1m: 100, adopted: true, accepted_str: "7", rejected_str: "1" }) =>
  renderToString(html`<${Ready} name="rig" writable=${extra.writable ?? true} shared=${extra.shared ?? 1} worker=${worker} detail=${detail(extra)} />`);

test("the inspector shows health outside Advanced and no chart ranges or change history", () => {
  assert.deepEqual(rigHealth(detail()), { average: "133.33 H/s", lastSeen: 2000 });
  assert.deepEqual(rigHealth({}), { average: null, lastSeen: null });
  const out = inspect();
  const [health, advanced] = out.split('<details class="rig-advanced">');
  for (const label of ["Status", "Last seen mining", "Software", "24 h hashrate", "Accepted shares", "Rejected shares"]) assert.match(health, new RegExp(label));
  assert.match(health, /RigForge 0.9.0 · 1.0.0 available/);
  assert.match(health, /133.33 H\/s average/);
  assert.doesNotMatch(health, /<button(?![^>]*>Close)/);
  assert.doesNotMatch(out, />24h<|>1w<|>All<|History|Hashrate by config/);
  assert.match(advanced, /Update this rig.*Upgrade rig….*Table.*JSON.*Apply to rig/s);
  const json = renderToString(html`<${class extends Ready { constructor(props) { super(props); this.state.mode = "json"; } }} name="rig" writable=${true} worker=${{ name: "rig" }} detail=${detail()} />`);
  assert.match(json, /Rig configuration JSON.*Load from file/s);
});

test("the inspector offers only the controls the rig is authorized for", () => {
  assert.match(inspect({ control_enabled: false }), /Rig control is off/);
  const unmanaged = inspect({ editable: false });
  assert.match(unmanaged, /Manage this rig/);
  assert.doesNotMatch(unmanaged, /Apply to rig|Upgrade rig/);
  assert.match(inspect({ rigforge_update: null }), /on the latest release it reports/);
  const shared = inspect({ shared: 2 });
  assert.match(shared, /2 rigs report the name rig/);
  assert.doesNotMatch(shared, /Apply to rig|Upgrade rig|Manage this rig/);
  const dirtyOffline = renderToString(html`<${class extends Ready { constructor(props) { super(props); this.state.tableEdits = { DONATION: "2" }; } }} name="rig" writable=${false} shared=${1} worker=${{ name: "rig" }} detail=${detail()} />`);
  assert.match(dirtyOffline, /<button type="button" disabled>Apply to rig<\/button>.*Rig changes are unavailable while disconnected or signed out/s);
  assert.match(dirtyOffline, /New RigForge release 1.0.0 available/);
  assert.doesNotMatch(dirtyOffline, /Unsaved/);
  assert.doesNotMatch(dirtyOffline, /Upgrade rig/);
  const dirtyShared = renderToString(html`<${class extends Ready { constructor(props) { super(props); this.state.tableEdits = { DONATION: "2" }; } }} name="rig" writable=${true} shared=${2} worker=${{ name: "rig" }} detail=${detail()} />`);
  assert.match(dirtyShared, /<button type="button" disabled>Apply to rig<\/button>.*Give each rig its own name/s);
  assert.doesNotMatch(dirtyShared, /Upgrade rig/);
  const offline = inspect({ writable: false });
  assert.match(offline, /unavailable while disconnected or signed out/);
  assert.doesNotMatch(offline, /Apply to rig|Upgrade rig|Manage this rig/);
  assert.match(inspect({ rigforge_update: { available: true, latest: "1.0.0", url: null } }), /1.0.0 is available, but its release page is not reported/);
  assert.match(inspect({ rigforge: null, rigforge_update: null }), /Not reported: this rig does not publish a RigForge version/);
  assert.match(inspect({ hashrate_history: { hashrate: [] } }), /Not recorded in the last 24 hours.*24 h hashrate<\/dt><dd>Unavailable/s);
});

test("a poll refreshes the inspector quietly, never over an edit, and an adopt keeps the form mounted", async () => {
  const fetched = [];
  const original = globalThis.fetch;
  globalThis.fetch = async (url) => {
    fetched.push(url);
    return { ok: true, json: async () => detail({ editable: true, rigforge: { version: "1.0.0" } }) };
  };
  try {
    const inspector = new Ready({ name: "rig a", worker: { name: "rig a" }, detail: detail({ editable: false }) });
    inspector.state.editText = JSON.stringify({ DONATION: 1 }, null, 2);
    inspector.setState = (next) => Object.assign(inspector.state, typeof next === "function" ? next(inspector.state) : next);
    inspector.props = { ...inspector.props, worker: { name: "rig a", h60: 2 } };
    inspector.componentDidUpdate({ worker: { name: "rig a" } });
    await new Promise((resolve) => setTimeout(resolve));
    assert.deepEqual(fetched, ["/api/worker?name=rig%20a&range=24h"]);
    assert.equal(inspector.state.phase, "ready");
    assert.equal(inspector.state.detail.rigforge.version, "1.0.0");
    inspector.state.tableEdits = { DONATION: "2" };
    inspector.componentDidUpdate({ worker: { name: "rig a" } });
    await inspector.load(true);
    assert.deepEqual(inspector.state.tableEdits, { DONATION: "2" });
    await inspector.load();
    assert.deepEqual(inspector.state.tableEdits, {});
    globalThis.fetch = async () => ({ ok: false, status: 502 });
    inspector.state.tableEdits = {};
    await inspector.load(true);
    assert.equal(inspector.state.stale, true);
    inspector.state.stale = false;
    await inspector.load();
    assert.equal(inspector.state.stale, true);
    assert.match(renderToString(inspector.render()), /could not be refreshed/);
    globalThis.fetch = async (url) => {
      fetched.push(url);
      return { ok: true, json: async () => detail() };
    };
    inspector.state.tableEdits = { DONATION: "9" };
    inspector.props = { ...inspector.props, shared: 1 };
    inspector.componentDidUpdate({ worker: inspector.props.worker, shared: 2 });
    await new Promise((resolve) => setTimeout(resolve));
    assert.deepEqual(inspector.state.tableEdits, {});
    assert.doesNotMatch(renderToString(inspector.render()), /could not be refreshed/);
  } finally {
    globalThis.fetch = original;
  }
});

test("a destination names one rig: first match wins, unknown and empty name nothing", () => {
  const workers = [
    { name: "zeta", status: "online", rate_1m: 10, adopted: true },
    { name: "dup", status: "online", rate_1m: 30, adopted: true },
    { name: "alpha", status: "offline" },
    { name: "dup", status: "online", rate_1m: 20, adopted: true },
  ];
  assert.equal(destinationRow(workers, "alpha").index, 2);
  assert.equal(destinationRow(workers, "dup").index, 1);
  assert.equal(destinationRow(workers, "missing"), undefined);
  assert.equal(destinationRow(workers, ""), undefined);
  assert.equal(destinationRow(workers, null), undefined);
  assert.equal(destinationRow(null, "alpha"), undefined);
});

test("a worker destination opens that rig once, an unknown name opens nothing, leaving re-arms it", () => {
  const state = { control_enabled: true, os_update: null, workers: [
    { name: "rig-a", status: "online", rate_1m: 1000, adopted: true },
    { name: "rig-b", status: "offline", h60: null },
  ] };
  const page = new MachinesPage({ state: null, worker: "rig-b" });
  page.setState = (next) => Object.assign(page.state, next);
  page.componentDidMount();
  assert.equal(page.state.inspect, null);
  page.props = { ...page.props, state };
  page.componentDidUpdate();
  assert.equal(page.state.inspect.name, "rig-b");
  assert.equal(page.state.inspect.worker, state.workers[1]);
  page.setState({ inspect: null });
  page.componentDidUpdate();
  assert.equal(page.state.inspect, null);
  page.props = { ...page.props, worker: null };
  page.componentDidUpdate();
  page.props = { ...page.props, worker: "rig-b" };
  page.componentDidUpdate();
  assert.equal(page.state.inspect.name, "rig-b");
  page.props = { ...page.props, worker: null };
  page.componentDidUpdate();
  assert.equal(page.state.inspect, null);
  const clicked = new MachinesPage({ state, worker: null });
  clicked.setState = (next) => Object.assign(clicked.state, next);
  clicked.componentDidMount();
  clicked.setState({ inspect: { name: "rig-a", index: 0, worker: state.workers[0] } });
  clicked.componentDidUpdate();
  assert.equal(clicked.state.inspect.name, "rig-a");
  const gone = new MachinesPage({ state, worker: "rig-z" });
  gone.setState = (next) => Object.assign(gone.state, next);
  gone.componentDidMount();
  assert.equal(gone.state.inspect, null);
});

test("the inspector reports unsaved or applying state to the guard that confirms before navigation", () => {
  const reports = [];
  const inspector = new RigInspector({
    name: "rig-a",
    worker: { name: "rig-a" },
    shared: 1,
    onDirtyChange: (key, dirty) => reports.push([key, dirty]),
  });
  inspector.componentDidUpdate(inspector.props);
  assert.deepEqual(reports.at(-1), ["rig-inspector", false]);
  inspector.state.detail = { writable_keys: ["DONATION"], last_applied: {}, rig_config: {} };
  inspector.state.editText = JSON.stringify(detailSnapshot(inspector.state.detail), null, 2);
  inspector.componentDidUpdate(inspector.props);
  assert.deepEqual(reports.at(-1), ["rig-inspector", false]);
  inspector.state.tableEdits = { DONATION: "2" };
  inspector.componentDidUpdate(inspector.props);
  assert.deepEqual(reports.at(-1), ["rig-inspector", true]);
  inspector.state.tableEdits = {};
  inspector.state.busy = true;
  inspector.componentDidUpdate(inspector.props);
  assert.deepEqual(reports.at(-1), ["rig-inspector", true]);
  inspector.componentWillUnmount();
  assert.deepEqual(reports.at(-1), ["rig-inspector", false]);
});

test("the local miner switch reads in plain words in the host review", () => {
  assert.equal(earningsWording("local_miner.enabled changed"), "Also mine on this box changed");
});
