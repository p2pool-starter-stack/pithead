import assert from "node:assert/strict";
import { test } from "node:test";

import { AdoptRigForm } from "../../../mining_dashboard/web/static/workers/workeradopt.mjs";

const TOKEN = "0123456789abcdef0123456789abcdef";
const ADOPT_PREVIEW = {
  id: "req-1",
  status: "previewed",
  destructive: true,
};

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

test("AdoptRigForm: a free-text rig_id label is not prefilled, so adoption proceeds without editing it", async () => {
  const inst = adoptForm({ rigId: "shed-1" });
  assert.equal(inst.state.rigId, "");
  inst.state.token = TOKEN;
  await withFetchSequence([{ body: { workers: { list: [] } } }, { body: ADOPT_PREVIEW }], async (calls) => {
    await inst.adopt();
    assert.equal(calls.length, 2);
    assert.equal("rig_id" in calls[1].body.config.workers.list[0], false);
  });
});
