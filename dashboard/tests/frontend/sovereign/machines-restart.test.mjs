import assert from "node:assert/strict";
import { test } from "node:test";
import { html } from "../../../mining_dashboard/web/static/app/preact.mjs";
import { RigInspector } from "../../../mining_dashboard/web/static/sovereign/machines-inspector.mjs";
import { RigRestart } from "../../../mining_dashboard/web/static/sovereign/machines-restart.mjs";
import { HistoryRow } from "../../../mining_dashboard/web/static/config/confighistory.mjs";
import { markerLabel } from "../../../mining_dashboard/web/static/workers/workerlogic.mjs";
import { renderToString } from "../helpers/render.mjs";
import { installStaleProbe, reply, STALE } from "../helpers/stalepage.mjs";

class Ready extends RigInspector {
  constructor(props) {
    super(props);
    Object.assign(this.state, { phase: "ready", detail: props.detail, editText: "{}" });
  }
}
const detail = (extra = {}) => ({
  control_enabled: true, editable: true, ip: null, writable_keys: [], last_applied: {}, rig_config: {},
  rigforge: { version: "1.20.0" }, rigforge_update: null, restart_supported: true, ...extra,
});
const inspect = (extra = {}, props = {}) =>
  renderToString(html`<${Ready} name="rig" writable=${true} shared=${1} worker=${{ name: "rig" }} detail=${detail(extra)} ...${props} />`);

test("Restart sits in Advanced only for a managed rig whose release offers it", () => {
  const [health, advanced] = inspect().split('<details class="rig-advanced">');
  assert.doesNotMatch(health, /Restart/);
  assert.match(advanced, /Restart rig….*Configuration/s);
  assert.doesNotMatch(inspect({ restart_supported: false }), /Restart rig/);
  assert.doesNotMatch(inspect({ restart_supported: undefined }), /Restart rig/);
  assert.doesNotMatch(inspect({ editable: false }), /Restart rig/);
  assert.doesNotMatch(inspect({ control_enabled: false }), /Restart rig/);
  assert.doesNotMatch(inspect({}, { shared: 2 }), /Restart rig/);
  assert.doesNotMatch(inspect({}, { writable: false }), /Restart rig/);
});

function restartInstance(props = {}) {
  const inst = new RigRestart({ name: "rig1", supported: true, canEdit: true, onDone: () => {}, ...props });
  inst.setState = (patch) => Object.assign(inst.state, typeof patch === "function" ? patch(inst.state, inst.props) : patch);
  return inst;
}

async function withFetch(handler, run) {
  const realFetch = globalThis.fetch;
  const realTimeout = globalThis.setTimeout;
  globalThis.fetch = handler;
  globalThis.setTimeout = (fn) => realTimeout(fn, 0);
  try {
    await run();
  } finally {
    globalThis.fetch = realFetch;
    globalThis.setTimeout = realTimeout;
  }
}

function button(node, label) {
  if (Array.isArray(node)) return node.map((child) => button(child, label)).find(Boolean);
  if (!node || typeof node !== "object") return null;
  const children = [node.props?.children].flat();
  return node.type === "button" && children.includes(label) ? node : button(node.props?.children, label);
}

test("a restart needs the confirmation, and cancel disarms it", async () => {
  const inst = restartInstance();
  const press = (label) => button(inst.render(), label).props.onClick();
  const posts = [];
  await withFetch(async (url) => {
    posts.push(url);
    return { ok: false, status: 409, json: async () => ({ error: "no" }) };
  }, async () => {
    press("Restart rig…");
    assert.equal(inst.state.armed, true);
    const armed = renderToString(inst.render());
    assert.match(armed, /Confirm restart.*Cancel/s);
    assert.doesNotMatch(armed, /Restart rig…/);
    press("Cancel");
    assert.equal(inst.state.armed, false);
    assert.deepEqual(posts, []);
    press("Restart rig…");
    await press("Confirm restart");
    assert.deepEqual(posts, ["/api/control/worker-restart"]);
  });
});

test("the outcome is polled to a settled status, not shown as accepted", async () => {
  let done = null;
  const inst = restartInstance({ onDone: (out) => (done = out) });
  const calls = [];
  let polls = 0;
  await withFetch(async (url, opts) => {
    calls.push([url, opts?.method, opts?.body]);
    if (url === "/api/control/worker-restart") return { ok: true, status: 202, json: async () => ({ id: "abc", status: "pending" }) };
    return polls++ < 1
      ? { ok: true, status: 202, json: async () => ({}) }
      : { ok: true, status: 200, json: async () => ({ status: "applied", change_id: "0123456789abcdef" }) };
  }, () => inst.restart());
  assert.deepEqual(calls[0], ["/api/control/worker-restart", "POST", JSON.stringify({ worker: "rig1" })]);
  assert.equal(calls[1][0], "/api/control/result?id=abc");
  assert.equal(inst.state.busy, false);
  assert.equal(done.status, "applied");
  const out = renderToString(inst.render());
  assert.match(out, /Applied.*0123456789abcdef/s);
  assert.doesNotMatch(out, /Queued on the rig/);
});

test("a refusal and a failed restart each render their own settled status", async () => {
  const refused = restartInstance();
  await withFetch(async () => ({ ok: false, status: 409, json: async () => ({ error: "This rig does not report a RigForge release that offers a restart." }) }), () => refused.restart());
  assert.match(renderToString(refused.render()), /Rejected.*does not report a RigForge release/s);
  const failed = restartInstance();
  await withFetch(async (url) => url === "/api/control/worker-restart"
    ? { ok: true, status: 202, json: async () => ({ id: "x" }) }
    : { ok: true, status: 200, json: async () => ({ status: "failed", reason: "miner never reported a hashrate" }) }, () => failed.restart());
  assert.match(renderToString(failed.render()), /Failed.*miner never reported a hashrate/s);
});

test("an expired session or a lost connection is an error that reloads the page, not a pending restart", async () => {
  for (const handler of [
    async () => reply(403),
    async () => {
      throw new TypeError("offline");
    },
  ]) {
    const probe = installStaleProbe();
    const inst = restartInstance();
    await withFetch(handler, () => inst.restart());
    await probe.settle();
    assert.equal(inst.state.busy, false);
    assert.equal(inst.state.result.status, "error");
    assert.equal(inst.state.result.error, STALE);
    assert.equal(probe.reloads.length, 1);
  }
});

test("a rig whose feed goes stale mid-restart keeps the panel and its outcome, with no new button", () => {
  const inst = restartInstance({ supported: false });
  assert.equal(renderToString(inst.render()), "");
  inst.state.busy = true;
  assert.match(renderToString(inst.render()), /Restarting/);
  inst.state.busy = false;
  inst.state.result = { status: "applied" };
  const out = renderToString(inst.render());
  assert.match(out, /Applied/);
  assert.doesNotMatch(out, /Restart rig…|Confirm restart/);
});

test("a settled restart refreshes the rig without discarding unsaved edits", () => {
  const seen = [];
  class Spy extends Ready {
    load(passive) {
      seen.push(passive);
    }
  }
  const inspector = new Spy({ name: "rig", writable: true, shared: 1, worker: { name: "rig" }, detail: detail() });
  const find = (node) => {
    if (Array.isArray(node)) return node.map(find).find(Boolean);
    if (!node || typeof node !== "object") return null;
    return node.type === RigRestart ? node : find(node.props?.children);
  };
  find(inspector.renderAdvanced(inspector.state.detail)).props.onDone({ status: "applied" });
  assert.deepEqual(seen, [true]);
});

test("a restart history row and chart marker read as a restart", () => {
  assert.equal(markerLabel({ type: "restart", status: "applied" }), "Restarted");
  assert.equal(markerLabel({ type: "restart", status: "failed", reason: "never live" }), "Restart failed — never live");
  assert.match(renderToString(HistoryRow({ row: { type: "restart", status: "applied", changes: {} } })), />restart</);
});
