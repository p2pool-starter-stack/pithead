// Unit tests for the click-to-adopt panel (#893): mining_dashboard/web/static/workers/workeradopt.mjs
// (AdoptRigForm's own fetch sequencing) and its routing inside Worker Inspect (workerview.mjs) —
// the "explain the gated state" half of the feature: an unadopted rig shows the adopt form instead
// of a dead-end message, an off channel still shows the off message.
//
// Same no-DOM pattern as workerview.test.mjs: instantiate directly, stub setState, walk render()
// with the dependency-free vnode renderer.
//
// Run with Node's built-in test runner (CI runs exactly this):
//     node --test dashboard/tests/frontend/
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";

import { App } from "../../../mining_dashboard/web/static/app/components.mjs";
import { AdoptRigForm } from "../../../mining_dashboard/web/static/workers/workeradopt.mjs";
import { WorkerInspect } from "../../../mining_dashboard/web/static/workers/workerview.mjs";
import { render, renderToString } from "../helpers/render.mjs";
import { installStaleProbe, reply, STALE, withFetch } from "../helpers/stalepage.mjs";

const FIXTURE = JSON.parse(readFileSync(new URL("../fixtures/state.json", import.meta.url)));
const TOKEN = "0123456789abcdef0123456789abcdef";

function stubSetState(inst) {
  inst.setState = (patch) => {
    const next = typeof patch === "function" ? patch(inst.state, inst.props) : patch;
    Object.assign(inst.state, next);
  };
}

function adoptForm(props = {}) {
  const inst = new AdoptRigForm({ name: "rig1", ip: "10.0.0.9", onAdopted: () => {}, ...props });
  stubSetState(inst);
  return inst;
}

// Queue of fetch responses, consumed in order — the three legs adopt() drives: GET /api/config,
// POST /api/control/preview, POST /api/control/commit.
function withFetchSequence(responses, fn) {
  const realFetch = globalThis.fetch;
  const calls = [];
  let i = 0;
  globalThis.fetch = async (url, opts) => {
    calls.push({ url, body: opts?.body ? JSON.parse(opts.body) : null });
    const r = responses[i++] || { body: { status: "error" } };
    return {
      ok: r.ok !== false,
      status: r.status || 200,
      json: async () => r.body,
      text: async () => ("text" in r ? r.text : JSON.stringify(r.body)),
    };
  };
  return fn(calls).finally(() => {
    globalThis.fetch = realFetch;
  });
}

// The first vnode in a render tree matching pred (the renderer runs no handlers, so a test that
// clicks one reaches it here).
function findVnode(v, pred) {
  if (Array.isArray(v)) {
    for (const c of v) {
      const hit = findVnode(c, pred);
      if (hit) return hit;
    }
    return null;
  }
  if (!v || typeof v !== "object") return null;
  return pred(v) ? v : findVnode(v.props?.children, pred);
}

// poll() sleeps between attempts; fire timers synchronously so a polling test doesn't wait on them.
function withInstantSleep(fn) {
  const realTimeout = globalThis.setTimeout;
  globalThis.setTimeout = (cb) => cb();
  return fn().finally(() => {
    globalThis.setTimeout = realTimeout;
  });
}

// --- Prefill -----------------------------------------------------------------------------------

test("AdoptRigForm: prefills host and the RigForge API ports", () => {
  const inst = adoptForm();
  assert.equal(inst.state.host, "10.0.0.9");
  assert.equal(inst.state.apiPort, "8081");
  assert.equal(inst.state.controlPort, "8082");
  assert.equal(inst.state.token, ""); // never prefilled — the operator must type it
  assert.match(renderToString(inst.render()), /value="10\.0\.0\.9"/);
});

test("AdoptRigForm: no observed ip yet still renders an empty, editable host field", () => {
  const inst = adoptForm({ ip: undefined });
  assert.equal(inst.state.host, "");
});

// --- Client-side validation gates the network entirely ------------------------------------------

test("AdoptRigForm: a malformed host is refused before any fetch happens", async () => {
  const inst = adoptForm();
  inst.state.host = "10.0.0.9:9999";
  await withFetchSequence([], async (calls) => {
    await inst.adopt();
    assert.equal(calls.length, 0);
  });
  assert.equal(inst.state.result.status, "error");
});

test("AdoptRigForm: a host resolving inside the stack's own network is refused after the config fetch, before preview", async () => {
  // The critical SSRF case: charset-valid, so validateAdoptFields alone wouldn't catch it — this
  // needs the live config (network.subnet) to classify, hence the check runs post-fetch.
  const inst = adoptForm();
  inst.state.host = "127.0.0.1";
  inst.state.token = TOKEN;
  await withFetchSequence([{ body: { network: { subnet: "172.28.0.0/24" } } }], async (calls) => {
    await inst.adopt();
    assert.equal(calls.length, 1); // only the /api/config read — never reached preview
    assert.equal(calls[0].url, "/api/config");
  });
  assert.equal(inst.state.result.status, "error");
  assert.match(inst.state.result.error, /own network/);
});

// --- The full preview -> typed APPLY -> commit round trip (#2641) ------------------------------

// What the host previews for an append-only adopt: one CONFIRM row, so the preview is destructive.
const ADOPT_PREVIEW = {
  id: "req-1",
  status: "previewed",
  destructive: true,
  changes: [
    {
      flag: "CONFIRM",
      key: "workers.list",
      msg: "Adopting a rig: rig1 at 10.0.0.9. The dashboard will send this rig's control token to that address.",
    },
  ],
};

test("AdoptRigForm: a well-formed submission previews, shows the host's warning, and waits for APPLY", async () => {
  const inst = adoptForm();
  inst.state.apiPort = "18081";
  inst.state.token = TOKEN;
  await withFetchSequence([{ body: { workers: { list: [] } } }, { body: ADOPT_PREVIEW }], async (calls) => {
    await inst.adopt();
    assert.equal(calls.length, 2); // config read and preview only: nothing commits unconfirmed
    assert.equal(calls[0].url, "/api/config");
    assert.equal(calls[1].url, "/api/control/preview");
    assert.deepEqual(calls[1].body.config.workers.list, [
      { name: "rig1", host: "10.0.0.9", port: 18081, control_port: 8082, token: TOKEN },
    ]);
  });
  assert.equal(inst.state.preview.id, "req-1");
  assert.equal(inst.state.result, null);
  const out = renderToString(inst.render());
  assert.match(out, /Adopting a rig: rig1 at 10\.0\.0\.9/);
  assert.match(out, /Type <code>APPLY<\/code> to confirm/);
  assert.match(out, /<button[^>]*disabled[^>]*>Confirm<\/button>/); // armed only by the typed word
  assert.match(out, /<input type="password" disabled/); // the previewed fields are locked
});

const LIVE_RIG = { name: "rig1", host: "10.0.0.9", port: 8081, control_port: 8082, token: { __secret__: true } };

test("AdoptRigForm: an existing rig prefills its address from the live config", async () => {
  const inst = adoptForm({ existing: true });
  await withFetchSequence([{ body: { workers: { list: [LIVE_RIG] } } }], () => inst.componentDidMount());
  assert.equal(inst.state.host, "10.0.0.9");
  assert.match(renderToString(inst.render()), /Remove this rig/);
});

test("AdoptRigForm: editing an existing rig replaces its descriptor and keeps the masked token", async () => {
  const inst = adoptForm({ existing: true });
  inst.state.host = "10.0.0.77";
  inst.state.token = TOKEN;
  await withFetchSequence([{ body: { workers: { list: [LIVE_RIG] } } }, { body: ADOPT_PREVIEW }], async (calls) => {
    await inst.adopt();
    assert.deepEqual(calls[1].body.config.workers.list, [
      { name: "rig1", host: "10.0.0.77", port: 8081, control_port: 8082, token: TOKEN },
    ]);
  });
  assert.equal(inst.state.preview.id, "req-1");
});

test("AdoptRigForm: an existing rig needs no token for a same-address save", async () => {
  const inst = adoptForm({ existing: true });
  inst.state.host = "10.0.0.9";
  await withFetchSequence([{ body: { workers: { list: [LIVE_RIG] } } }, { body: ADOPT_PREVIEW }], async (calls) => {
    await inst.adopt();
    assert.deepEqual(calls[1].body.config.workers.list, [LIVE_RIG]);
  });
});

test("AdoptRigForm: Remove previews the list without the rig and still waits for APPLY", async () => {
  const inst = adoptForm({ existing: true });
  await withFetchSequence([{ body: { workers: { list: [LIVE_RIG] } } }, { body: ADOPT_PREVIEW }], async (calls) => {
    await inst.remove();
    assert.equal(calls.length, 2);
    assert.deepEqual(calls[1].body.config.workers.list, []);
  });
  assert.equal(inst.state.preview.id, "req-1");
});

test("AdoptRigForm: the typed APPLY rides the commit and an applied result notifies", async () => {
  const inst = adoptForm();
  inst.state.preview = ADOPT_PREVIEW;
  inst.state.confirmText = "APPLY";
  let notified = 0;
  inst.props.onAdopted = () => notified++;
  assert.doesNotMatch(renderToString(inst.render()), /<button[^>]*disabled[^>]*>Confirm<\/button>/);
  await withFetchSequence([{ body: { id: "req-1", status: "applied" } }], async (calls) => {
    await inst.confirm();
    assert.equal(calls[0].url, "/api/control/commit");
    assert.deepEqual(calls[0].body, { id: "req-1", confirm: "APPLY" });
  });
  assert.equal(inst.state.result.status, "applied");
  assert.equal(inst.state.preview, null);
  assert.equal(notified, 1);
  assert.match(renderToString(inst.render()), /next worker poll/);
});

test("AdoptRigForm: Cancel drops the preview without committing", async () => {
  const inst = adoptForm();
  inst.state.preview = ADOPT_PREVIEW;
  inst.state.confirmText = "APP";
  const confirmStep = findVnode(inst.render(), (v) => typeof v.props?.onCancel === "function");
  await withFetchSequence([], async (calls) => {
    confirmStep.props.onCancel();
    assert.equal(calls.length, 0);
  });
  assert.equal(inst.state.preview, null);
  assert.match(renderToString(inst.render()), /Adopt this rig/);
});

test("AdoptRigForm: an empty successful commit response polls the retained preview id", async () => {
  const inst = adoptForm();
  inst.state.preview = ADOPT_PREVIEW;
  inst.state.confirmText = "APPLY";
  await withInstantSleep(() =>
    withFetchSequence(
      [{ text: "" }, { body: { id: "req-1", status: "applied" } }],
      async (calls) => {
        await inst.confirm();
        assert.equal(calls[1].url, "/api/control/result?id=req-1");
      },
    ),
  );
  assert.equal(inst.state.result.status, "applied");
});

test("AdoptRigForm: a rejected preview surfaces the host's reason and never commits", async () => {
  const inst = adoptForm();
  inst.state.token = TOKEN;
  await withFetchSequence(
    [
      { body: {} },
      { body: { id: "req-1", status: "rejected", error: "edits or removes a rig the dashboard already controls" } },
    ],
    async (calls) => {
      await inst.adopt();
      assert.equal(calls.length, 2); // never reached commit
    },
  );
  assert.equal(inst.state.result.status, "rejected");
  assert.equal(inst.state.preview, null);
  assert.match(inst.state.result.error, /already controls/);
});

test("AdoptRigForm: a disruptive row beyond the adopt is refused, never offered for APPLY", async () => {
  // The operator reviews only the adopt row here; a proposal that also flags another key as
  // disruptive carried more than the new descriptor and must not reach the typed confirmation.
  const inst = adoptForm();
  inst.state.token = TOKEN;
  const extra = { flag: "CONFIRM", key: "MONERO_PRUNE", msg: "pruning off" };
  await withFetchSequence(
    [{ body: {} }, { body: { ...ADOPT_PREVIEW, changes: [...ADOPT_PREVIEW.changes, extra] } }],
    async (calls) => {
      await inst.adopt();
      assert.equal(calls.length, 2); // never reached commit
    },
  );
  assert.equal(inst.state.result.status, "error");
  assert.equal(inst.state.preview, null);
});

test("AdoptRigForm: calls onAdopted only once the commit actually applied", async () => {
  const inst = adoptForm();
  inst.state.preview = ADOPT_PREVIEW;
  inst.state.confirmText = "APPLY";
  let notified = 0;
  inst.props.onAdopted = () => notified++;
  await withFetchSequence([{ body: { id: "req-1", status: "failed", error: "apply failed" } }], async () =>
    inst.confirm(),
  );
  assert.equal(notified, 0); // a failed commit must not claim success
  assert.equal(inst.state.result.status, "failed");
});

// --- Routed from Worker Inspect (#893 item 2: explain the gated state) ------------------------

const BASE_DETAIL = {
  name: "rig1",
  found: true,
  status: "online",
  hashrate: "1.0 kH/s",
  rigforge: null,
  writable_keys: ["DONATION"],
  last_applied: {},
  history: [],
  hashrate_history: { hashrate: [], markers: [] },
};

function inspectInstance(detail) {
  const inst = new WorkerInspect({ name: "rig1", onClose: () => {} });
  stubSetState(inst);
  inst.state = { ...inst.state, phase: "ready", detail, editText: "{}" };
  return inst;
}

test("Worker Inspect: an unadopted rig with the control channel on shows the adopt form", () => {
  const out = renderToString(
    inspectInstance({ ...BASE_DETAIL, editable: false, control_enabled: true, ip: "10.0.0.9" }).render(),
  );
  assert.match(out, /Adopt this rig/);
  assert.doesNotMatch(out, /Config editing is off/);
});

test("Worker Inspect: the control channel off shows the off message, not the adopt form", () => {
  const out = renderToString(
    inspectInstance({ ...BASE_DETAIL, editable: false, control_enabled: false }).render(),
  );
  assert.match(out, /Config editing is off/);
  assert.doesNotMatch(out, /Adopt this rig/);
});

test("Worker Inspect: an already-adopted (editable) rig shows the editor, not the adopt form", () => {
  const out = renderToString(
    inspectInstance({ ...BASE_DETAIL, editable: true, control_enabled: true }).render(),
  );
  assert.match(out, /Apply to rig/);
  assert.doesNotMatch(out, /Adopt this rig/);
});

// --- The table badge routes into the dialog instead of straight to GitHub (#893 item 3) --------

const UI = {
  view: "advanced",
  range: "all",
  window: null,
  series: {},
  avg: "10m",
  theme: "auto",
  sortIndex: null,
  sortAsc: true,
};
const noop = () => {};
const HANDLERS = {
  onRange: noop,
  onSort: noop,
  onView: noop,
  onTheme: noop,
  onZoom: noop,
  onResetZoom: noop,
  onToggleSeries: noop,
  onAvgWindow: noop,
  onDismissHint: noop,
  onCloseInspect: noop,
};

function withRigUpdate(onInspect, controlEnabled) {
  const state = structuredClone(FIXTURE);
  state.control_enabled = controlEnabled;
  state.workers[0].rigforge_update = { available: true, latest: "v1.11.2", url: "https://h/v1.11.2" };
  return render(App, { state, connected: true, ui: UI, onInspect, ...HANDLERS });
}

test("table badge: with Worker Inspect available, it's a button (opens the dialog), not a link", () => {
  const out = withRigUpdate(noop, true);
  assert.match(out, /<button[^>]*>rf v1\.11\.2 available/);
  assert.doesNotMatch(out, /<a[^>]*>rf v1\.11\.2 available/);
});

test("table badge: with the control channel off, it falls back to the old release-notes link", () => {
  const out = withRigUpdate(noop, false);
  assert.match(out, /<a[^>]*href="https:\/\/h\/v1\.11\.2"[^>]*>rf v1\.11\.2 available/);
});

const ADOPT_LEGS = [
  ["config", 0],
  ["preview", 1],
  ["commit", 2],
];

for (const [leg, index] of ADOPT_LEGS) {
  for (const [name, fail, text, reloads] of [
    ["401 with body text", () => reply(401, "login required"), STALE, 1],
    ["a network reject", () => Promise.reject(new TypeError("Failed to fetch")), STALE, 1],
    ["a plain-text 500", () => reply(500, "control spool is full"), "control spool is full", 0],
  ]) {
    test(`AdoptRigForm: ${name} on the ${leg} request shows ${JSON.stringify(text)}`, async () => {
      const probe = installStaleProbe();
      const inst = adoptForm();
      inst.state.token = TOKEN;
      inst.state.preview = { id: "req-1" };
      const legs = [
        () => reply(200, JSON.stringify({ workers: { list: [] } })),
        () => reply(200, JSON.stringify(ADOPT_PREVIEW)),
        () => reply(200, JSON.stringify({ status: "applied" })),
      ];
      legs[index] = fail;
      const sequence = leg === "commit" ? [fail] : legs;
      let n = 0;
      await withFetch(
        async () => sequence[n++](),
        async () => {
          if (leg === "commit") await inst.confirm();
          else await inst.adopt();
        },
      );
      await probe.settle();
      assert.equal(inst.state.result.error, text);
      assert.equal(probe.reloads.length, reloads);
    });
  }
}

test("AdoptRigForm: a rigId prop prefills the rig_id field; its absence hides the field", () => {
  const inst = adoptForm({ rigId: "0a1b2c3d4e5f60718293a4b5c6d7e8f9" });
  assert.equal(inst.state.rigId, "0a1b2c3d4e5f60718293a4b5c6d7e8f9");
  assert.match(renderToString(inst.render()), /value="0a1b2c3d4e5f60718293a4b5c6d7e8f9"/);
  const bare = adoptForm();
  assert.equal(bare.state.rigId, "");
  assert.doesNotMatch(renderToString(bare.render()), /rig_id/);
});

test("AdoptRigForm: a prefilled rig_id rides the previewed config", async () => {
  const inst = adoptForm({ rigId: "0a1b2c3d4e5f60718293a4b5c6d7e8f9" });
  inst.state.apiPort = "18081";
  inst.state.token = TOKEN;
  await withFetchSequence([{ body: { workers: { list: [] } } }, { body: ADOPT_PREVIEW }], async (calls) => {
    await inst.adopt();
    assert.deepEqual(calls[1].body.config.workers.list, [
      {
        name: "rig1",
        host: "10.0.0.9",
        port: 18081,
        control_port: 8082,
        token: TOKEN,
        rig_id: "0a1b2c3d4e5f60718293a4b5c6d7e8f9",
      },
    ]);
  });
});

test("AdoptRigForm: a malformed rig_id is dropped, not carried into the previewed config", async () => {
  const inst = adoptForm({ rigId: "not-hex" });
  inst.state.apiPort = "18081";
  inst.state.token = TOKEN;
  await withFetchSequence([{ body: { workers: { list: [] } } }, { body: ADOPT_PREVIEW }], async (calls) => { await inst.adopt();
    assert.deepEqual(calls[1].body.config.workers.list, [
      { name: "rig1", host: "10.0.0.9", port: 18081, control_port: 8082, token: TOKEN },
    ]);
  });
});
