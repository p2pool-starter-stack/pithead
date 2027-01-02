import assert from "node:assert/strict";
import { test } from "node:test";

import { installFreshness } from "../../../mining_dashboard/web/static/app/freshness.mjs";
import { ConfigView, runUpgrade } from "../../../mining_dashboard/web/static/config/configview.mjs";
import { controlBusy } from "../../../mining_dashboard/web/static/config/controlclient.mjs";
import { fetchClientKey } from "../../../mining_dashboard/web/static/network/onionurl.mjs";
import { runBackup } from "../../../mining_dashboard/web/static/system/backupview.mjs";
import { runDiag } from "../../../mining_dashboard/web/static/system/diagview.mjs";
import { PowerControl } from "../../../mining_dashboard/web/static/system/power.mjs";
import { RestartAllControl } from "../../../mining_dashboard/web/static/system/stackactions.mjs";
import {
  fetchOldest,
  runSupportBundle,
} from "../../../mining_dashboard/web/static/system/supportbundle.mjs";
import { AdoptRigForm } from "../../../mining_dashboard/web/static/workers/workeradopt.mjs";
import { RigUpgrade } from "../../../mining_dashboard/web/static/workers/workerupgrade.mjs";
import { renderToString } from "../helpers/render.mjs";
import { readyInstance, stubSetState } from "../workers/workerview-helpers.mjs";

installFreshness({
  reload() {},
  store: { getItem: () => null, setItem() {} },
  fetchFn: async () => ({ ok: true }),
  sleep: async () => {},
});

function stubbed(Cls, props = {}, state = {}) {
  const c = new Cls(props);
  c.props = props;
  Object.assign(c.state, state);
  stubSetState(c);
  return c;
}

const REQUESTS = {
  "a diagnostics request": () => runDiag("diag-doctor", {}),
  "Restart all": () => stubbed(RestartAllControl).restart(),
  "a backup": () => runBackup(true),
  "an onion client key": () => fetchClientKey(),
  "a stack upgrade": () => runUpgrade("v2.0.0"),
  "a support bundle": () => runSupportBundle({ hours: 1 }),
  "a support bundle range": () => fetchOldest(),
  "a configuration preview": () => {
    const view = stubbed(ConfigView);
    view.buildProposed = () => ({ config: {} });
    return view.save();
  },
  "a configuration commit": () => stubbed(ConfigView, {}, { preview: { id: "p1" } }).commit(),
  "a rig adoption preview": () =>
    stubbed(
      AdoptRigForm,
      { name: "rig1", ip: "192.168.1.9" },
      { token: "0123456789abcdef0123456789abcdef" },
    ).adopt(),
  "a rig adoption commit": () =>
    stubbed(AdoptRigForm, { name: "rig1" }, { preview: { id: "p1" } }).confirm(),
  "a rig upgrade": () =>
    stubbed(RigUpgrade, {
      name: "rig1",
      update: { latest: "v1.2.0" },
      onDone() {},
    }).upgrade(),
  "a rig configuration apply": () => {
    const inspect = readyInstance();
    Object.assign(inspect.state, { mode: "json", editText: '{"DONATION": 9}' });
    return inspect.apply();
  },
};

const power = () => {
  const props = { os: { step: "idle", boot_id: "boot-1" }, phase: "idle", lock() {} };
  const c = new PowerControl(props);
  c.props = props;
  c.renders = 0;
  c.setState = (patch) => {
    c.renders++;
    Object.assign(c.state, patch);
  };
  return c;
};

const disabled = (c) => (renderToString(c.render()).match(/<button[^>]*disabled/g) || []).length;

const REFUSED = {
  status: 400,
  ok: false,
  text: async () => "refused",
  json: async () => ({ status: "rejected" }),
};

async function heldRequest(start, whileHeld) {
  const realFetch = globalThis.fetch;
  const held = [];
  globalThis.fetch = () => new Promise((resolve) => held.push(resolve));
  try {
    const request = Promise.resolve(start()).catch(() => {});
    await new Promise((resolve) => setImmediate(resolve));
    assert.equal(held.length, 1, "the request reached the network");
    whileHeld();
    held[0](REFUSED);
    await request;
  } finally {
    globalThis.fetch = realFetch;
  }
}

for (const [name, start] of Object.entries(REQUESTS)) {
  test(`${name} in flight disables both power buttons and says why`, async () => {
    const c = power();
    assert.equal(disabled(c), 0);
    await heldRequest(start, () => {
      assert.equal(disabled(c), 2);
      assert.match(renderToString(c.render()), /Another control request is in progress\./);
    });
    assert.equal(controlBusy(), false);
    assert.equal(disabled(c), 0);
  });
}

test("a mounted power control redraws when another request starts and ends", async () => {
  const c = power();
  c.componentDidMount();
  await heldRequest(REQUESTS["Restart all"], () => assert.equal(c.renders, 1));
  assert.equal(c.renders, 2);
  c.componentWillUnmount();
  await heldRequest(REQUESTS["Restart all"], () => {});
  assert.equal(c.renders, 2);
});

test("a confirmed reboot is not sent while another request is in flight", async () => {
  const c = power();
  c.choose("power-reboot");
  c.state.confirm = "REBOOT";
  await heldRequest(REQUESTS["Restart all"], () => {
    assert.match(
      renderToString(c.render()),
      /Unavailable: Another control request is in progress\./,
    );
    c.order();
  });
  assert.equal(c.state.phase, "confirm");
});
