import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { html } from "../../../mining_dashboard/web/static/app/preact.mjs";
import { Topology } from "../../../mining_dashboard/web/static/sovereign/inspect.mjs";
import { Maintenance, ServerHealth } from "../../../mining_dashboard/web/static/sovereign/maintenance.mjs";
import { OverviewAdvanced } from "../../../mining_dashboard/web/static/sovereign/overview.mjs";
import { renderToString } from "../helpers/render.mjs";

const fixture = () => JSON.parse(readFileSync(new URL("../fixtures/state.json", import.meta.url)));
const view = (instance) => renderToString(instance.render(instance.props, instance.state));

function host(t, ...results) {
  const instance = new Maintenance({ state: { control_enabled: true } });
  instance.setState = (patch) => Object.assign(instance.state, patch);
  t.mock.method(globalThis, "setTimeout", (callback) => callback());
  const calls = [];
  t.mock.method(globalThis, "fetch", async (url) => {
    calls.push(url);
    if (!url.includes("result?")) return Response.json({ id: "report-id" }, { status: 202 });
    const result = results.length > 1 ? results.shift() : results[0];
    return Response.json(result, { status: result ? 200 : 202 });
  });
  return { instance, calls };
}

test("read-only maintenance points at the CLI and offers no service or power controls", () => {
  const out = renderToString(html`<${Maintenance} state=${{ control_enabled: false }} />`);
  assert.match(out, /pithead doctor/);
  assert.match(out, /pithead support-bundle/);
  assert.doesNotMatch(out, /Show recent log|Restart|Reboot|Power off/);
});

test("health reports retain timestamps and service, worker and machine checks", async (t) => {
  const doctor = {
    summary: { fail: 1, warn: 1, ok: 1 },
    checks: [
      { status: "fail", message: "monerod is not answering" },
      { status: "warn", message: "worker sample unavailable" },
      { status: "ok", message: "Disk is writable" },
    ],
  };
  const { instance } = host(t, { status: "applied", doctor, ts: 100 });
  await instance.runHealth();
  const out = view(instance);
  assert.match(out, /1 failing, 1 warning, 1 ok/);
  assert.match(out, /1970-01-01T00:01:40.000Z/);
  for (const text of ["monerod", "xmrig-proxy", "Machine checks", "Disk is writable"])
    assert.ok(out.includes(text));
  assert.equal(instance.state.waiting, null);
});

for (const result of [{ status: "failed", error: "Host refused" }, { status: "applied" }, { doctor: [] }])
  test(`unusable health results do not invent reports: ${JSON.stringify(result)}`, async (t) => {
    const { instance } = host(t, result);
    instance.state.report = { doctor: { checks: [{ status: "ok", message: "Old check" }] }, ts: 1 };
    await instance.runHealth();
    assert.equal(instance.state.report, null);
    assert.match(instance.state.healthError, /Host refused|no report/);
  });

test("a queued or running request stays uncertain after the polling wait expires", async (t) => {
  const { instance } = host(t, null);
  const pending = instance.runHealth();
  assert.equal(instance.state.waiting, "health");
  assert.match(view(instance), /queued or running/);
  await pending;
  assert.match(instance.state.healthError, /may still be queued or running/);
});

test("the host support bundle downloads only after the identifier review", async (t) => {
  const { instance, calls } = host(t, { status: "applied", archive: "pithead-support.zip" });
  await instance.prepare();
  assert.ok(calls[0].endsWith("/api/control/support-bundle"));
  assert.match(view(instance), /IP addresses, hostnames and other identifiers can remain/);
  const before = calls.length;
  await instance.download();
  assert.equal(calls.length, before);
  instance.state.reviewed = true;
  t.mock.method(URL, "createObjectURL", () => "blob:bundle");
  const clicked = [];
  const document = globalThis.document;
  globalThis.document = {
    createElement: () => ({ click() { clicked.push(this.download); }, remove() {} }),
    body: { appendChild() {} },
  };
  t.after(() => {
    globalThis.document = document;
  });
  t.mock.method(globalThis, "fetch", async (url) => {
    assert.equal(url, "/api/control/support-bundle-download?id=report-id");
    return new Response("zip");
  });
  await instance.download();
  assert.deepEqual(clicked, ["pithead-support.zip"]);
});

test("a new collection clears the earlier review and a refused one exports nothing", async (t) => {
  const { instance } = host(t, { status: "rejected", error: "Collected less than a minute ago" });
  instance.state.bundle = { id: "old" };
  instance.state.reviewed = true;
  await instance.prepare();
  assert.equal(instance.state.bundle, null);
  assert.equal(instance.state.reviewed, false);
  assert.match(view(instance), /less than a minute ago/);
});

test("read-only and in-flight maintenance submit nothing", async (t) => {
  const { instance, calls } = host(t, {});
  instance.state.bundle = { id: "report" };
  instance.state.reviewed = true;
  instance.props.state.control_enabled = false;
  await instance.runHealth();
  await instance.prepare();
  await instance.download();
  instance.props.state.control_enabled = true;
  instance.state.waiting = "health";
  await instance.runHealth();
  await instance.prepare();
  await instance.download();
  assert.equal(calls.length, 0);
});

test("server health reads host_resources with units and freshness and never fills gaps", () => {
  const sample = (value) => ({ state: "available", reason: null, age_seconds: 12, value });
  const GiB = 1024 ** 3;
  const out = renderToString(html`<${ServerHealth} state=${{
    host_resources: {
      cpu: sample(0),
      load: sample([1, 2, 3]),
      memory: sample({ total: 16 * GiB, used: 4 * GiB, available: 12 * GiB }),
      swap: { state: "unavailable", reason: "unsupported", value: null },
      filesystem: sample({ total: 100 * GiB, used: 40 * GiB }),
      hugepages: sample({ total: 0, used: 0, free: 0 }),
      capacity_outlook: { state: "estimated", days_remaining: 30.9, growth_bytes_per_day: 2 * GiB },
    },
  }} />`);
  for (const text of [
    "0.0% · measured 12 s ago",
    "1, 2, 3",
    "4.0 / 16.0 GiB, 12.0 GiB available",
    "40.0 / 100.0 GiB",
    "0 / 0 pages",
    "Unavailable (unsupported)",
    "about 30 days of disk left at the recent growth of 2.0 GiB a day",
  ])
    assert.ok(out.includes(text), text);
  assert.match(out, /Server uptime<\/dt><dd>Not reported/);
  assert.doesNotMatch(out, /needs attention\. Run/);
});

test("the producer fixture renders unavailable readings and pressure is flagged", () => {
  const out = renderToString(html`<${ServerHealth} state=${fixture()} />`);
  assert.match(out, /Unavailable \(missing\)/);
  assert.doesNotMatch(out, /undefined|null|NaN/);
  const bad = renderToString(html`<${ServerHealth} state=${{ system: { disk: { level: "high" } }, db_healthy: false }} />`);
  assert.match(bad, /Memory, disk or database needs attention/);
  assert.match(bad, /Database<\/dt><dd>Needs attention/);
});

test("the topology omits disabled Tari and keeps configuration separate from measurements", () => {
  const state = {
    overview: { tari_enabled: false },
    tari: { active: false },
    topology: {
      nodes: [
        { id: "tari", label: "Tari node" },
        { id: "monerod", label: "Monero", remote: true },
        { id: "p2pool", label: "P2Pool" },
      ],
      edges: [
        { from: "p2pool", to: "tari", route: "lan", label: "gRPC" },
        { from: "p2pool", to: "monerod", route: "lan", label: "RPC" },
      ],
    },
  };
  const out = renderToString(html`<${Topology} state=${state} />`);
  assert.doesNotMatch(out, /Tari node|gRPC ·/);
  assert.match(out, /P2Pool → Monero: LAN · RPC/);
  assert.match(out, /not observed traffic or proof of reachability/);
});

test("Inspect carries node, network and pool statistics beside the topology", () => {
  const state = fixture();
  state.overview = { ...state.overview, tari_enabled: true };
  state.tari = { active: false, status: "Synced", height: "42" };
  const out = renderToString(html`<${OverviewAdvanced} section="inspect" state=${state} />`);
  for (const text of [state.monero.health.status, state.pool.peers, state.pool.pplns_win, state.network.reward])
    assert.ok(out.includes(String(text)), String(text));
  assert.match(out, /Tari · Synced · height 42/);
  assert.match(out, /Snapshot time/);
});
