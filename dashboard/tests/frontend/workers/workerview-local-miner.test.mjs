import assert from "node:assert/strict";
import { test } from "node:test";
import { renderToString } from "../helpers/render.mjs";
import { DETAIL, readyInstance } from "./workerview-helpers.mjs";

test("the built-in miner's inspect view offers no adopt form (#4650)", () => {
  const unadopted = { ...DETAIL, editable: false, ip: "10.0.0.9", rig_id: null };
  assert.match(renderToString(readyInstance(unadopted).render()), /Adopt this rig/);
  const own = renderToString(readyInstance({ ...unadopted, ip: "this machine", local_miner: true }).render());
  assert.doesNotMatch(own, /Adopt this rig/);
  assert.match(own, /built-in miner on this machine/);
});
