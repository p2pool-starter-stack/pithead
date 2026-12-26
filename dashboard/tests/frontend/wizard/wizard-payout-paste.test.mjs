import assert from "node:assert/strict";
import { test } from "node:test";
import { renderToString } from "../helpers/render.mjs";
import { DISKS, appOn, stateFor } from "./wizard-helpers.mjs";

const PRIMARY = `4${"A".repeat(94)}`;
const SUBADDRESS = `8${"B".repeat(94)}`;
const INTEGRATED = `4${"C".repeat(105)}`;

async function paste(value) {
  const { inst, restore } = await appOn([stateFor("setup")]);
  inst.edit("monero.wallet_address")({ target: { type: "text", value } });
  return { inst, restore };
}

function applyDisabled(inst) {
  const out = renderToString(inst.render());
  return /<button[^>]*type="submit"[^>]*disabled/.test(out) || /<button[^>]*disabled[^>]*type="submit"/.test(out);
}

async function submitCount(inst) {
  let posts = 0;
  const real = globalThis.fetch;
  globalThis.fetch = async () => {
    posts += 1;
    return { ok: true, status: 200, json: async () => ({}) };
  };
  await inst.submit({ preventDefault() {} });
  globalThis.fetch = real;
  return posts;
}

for (const [name, value, message] of [
  ["a subaddress", SUBADDRESS, /subaddress/],
  ["an integrated address", INTEGRATED, /integrated/],
]) {
  test(`${name} keeps Apply disabled, sends no /submit and keeps the explanation`, async () => {
    const { inst, restore } = await paste(value);
    assert.ok(applyDisabled(inst));
    assert.equal(await submitCount(inst), 0);
    assert.match(renderToString(inst.render()), message);
    restore();
  });
}

test("a primary address pasted with surrounding whitespace is stored and sent trimmed", async () => {
  const { inst, restore } = await paste(`  ${PRIMARY} \n`);
  assert.equal(inst.state.cfg.monero.wallet_address, PRIMARY);
  assert.ok(!applyDisabled(inst));
  let body = "";
  const real = globalThis.fetch;
  globalThis.fetch = async (_url, init) => {
    body = String(init.body);
    return { ok: true, status: 200, json: async () => ({}) };
  };
  await inst.submit({ preventDefault() {} });
  globalThis.fetch = real;
  assert.equal(JSON.parse(new URLSearchParams(body).get("config")).monero.wallet_address, PRIMARY);
  restore();
});

test("an untrimmed address that arrives through the JSON pane is sent trimmed", async () => {
  const { inst, restore } = await appOn([stateFor("setup")]);
  inst.editJson({ target: { value: JSON.stringify({ monero: { wallet_address: `${PRIMARY} ` } }) } });
  let body = "";
  const real = globalThis.fetch;
  globalThis.fetch = async (_url, init) => {
    body = String(init.body);
    return { ok: true, status: 200, json: async () => ({}) };
  };
  await inst.submit({ preventDefault() {} });
  globalThis.fetch = real;
  assert.equal(JSON.parse(new URLSearchParams(body).get("config")).monero.wallet_address, PRIMARY);
  restore();
});

test("a rig is not blocked by the payout address it never asks for", async () => {
  const { inst, restore } = await appOn([stateFor("setup")]);
  inst.edit("monero.wallet_address")({ target: { type: "text", value: SUBADDRESS } });
  inst.setRole({ target: { value: "rig" } });
  inst.state.rigPool = "pool.example:3333";
  assert.ok(!applyDisabled(inst));
  assert.equal(await submitCount(inst), 1);
  restore();
});

test("a non-string address in the JSON pane does not break the page", async () => {
  const { inst, restore } = await appOn([stateFor("setup")]);
  inst.editJson({ target: { value: JSON.stringify({ monero: { wallet_address: 123 } }) } });
  assert.doesNotThrow(() => renderToString(inst.render()));
  assert.equal(await submitCount(inst), 0);
  restore();
});

test("a subaddress that arrives through the JSON pane disables Apply and shows why", async () => {
  const { inst, restore } = await appOn([stateFor("setup")]);
  inst.editJson({ target: { value: JSON.stringify({ monero: { wallet_address: SUBADDRESS } }) } });
  assert.ok(applyDisabled(inst));
  assert.match(renderToString(inst.render()), /<p class="c-bad">[^<]*subaddress/);
  restore();
});

test("keep everything on a preserved disk is not blocked by a hidden invalid address", async () => {
  const { inst, restore } = await appOn([stateFor("installer", { disks: DISKS })]);
  inst.setState({ chosen: "sda", wipe: "all" });
  inst.edit("monero.wallet_address")({ target: { type: "text", value: SUBADDRESS } });
  assert.ok(applyDisabled(inst));
  inst.setState({ wipe: "keep", confirm: "sda" });
  const out = renderToString(inst.render());
  assert.doesNotMatch(out, /Monero payout address/);
  assert.ok(!applyDisabled(inst));
  let body = "";
  let posts = 0;
  const real = globalThis.fetch;
  globalThis.fetch = async (_url, init) => {
    posts += 1;
    body = String(init.body);
    return { ok: true, status: 200, json: async () => ({}) };
  };
  await inst.submit({ preventDefault() {} });
  globalThis.fetch = real;
  assert.equal(posts, 1);
  const sent = new URLSearchParams(body);
  assert.equal(sent.get("disk"), "sda");
  assert.equal(sent.get("wipe"), "keep");
  assert.equal(sent.get("confirm"), "sda");
  assert.equal(sent.get("config"), null);
  restore();
});
