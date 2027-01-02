import assert from "node:assert/strict";
import { test } from "node:test";
import { renderToString } from "../helpers/render.mjs";
import { appOn, stateFor } from "./wizard-helpers.mjs";

const PRIMARY = `4${"A".repeat(94)}`;
const SUBADDRESS = `8${"B".repeat(94)}`;
const SUBADDRESS_EXPLANATION =
  "That is a subaddress (8…). p2pool cannot pay it — use your primary address.";
const PRIMARY_OK = "Looks like a valid primary address.";

const PAYOUT_INPUT = /<(input|textarea)\b[^>]*placeholder="4… \(95 characters\)"[^>]*>/;

function paste(inst, raw) {
  const field = renderToString(inst.render()).match(PAYOUT_INPUT);
  assert.ok(field, "the page renders the payout field");
  assert.equal(field[1], "input", "the payout field is a single-line input");
  const type = field[0].match(/\btype="([^"]*)"/)?.[1] ?? "text";
  assert.equal(type, "text", "the payout field is a text input");
  const value = raw.replace(/[\r\n]/g, "");
  inst.edit("monero.wallet_address")({ target: { type, value } });
}

async function submitted(inst) {
  const calls = [];
  const real = globalThis.fetch;
  globalThis.fetch = async (url, opts) => {
    calls.push({ url: String(url), body: opts?.body });
    return { ok: true, status: 200, json: async () => stateFor("setup"), text: async () => "" };
  };
  await inst.submit({ preventDefault() {} });
  globalThis.fetch = real;
  return calls.filter((call) => call.url.includes("/submit"));
}

test("a pasted subaddress shows its explanation before any submit is sent (#4352)", async () => {
  const { inst, restore } = await appOn([stateFor("setup")]);
  const real = globalThis.fetch;
  const sent = [];
  globalThis.fetch = async (url) => {
    sent.push(String(url));
    return { ok: true, status: 200, json: async () => ({}), text: async () => "" };
  };
  try {
    paste(inst, SUBADDRESS);
    await new Promise((resolve) => setTimeout(resolve, 20));
    const out = renderToString(inst.render());
    assert.ok(out.includes(SUBADDRESS_EXPLANATION), "the page names the subaddress mistake");
    assert.match(out, /c-bad/);
    assert.deepEqual(sent, [], "pasting alone sends nothing");
  } finally {
    globalThis.fetch = real;
    restore();
  }
});

test("a pasted subaddress is stopped on the page: Apply disabled, no /submit sent (#4352, #4735)", async () => {
  const { inst, restore } = await appOn([stateFor("setup")]);
  paste(inst, SUBADDRESS);
  const out = renderToString(inst.render());
  assert.ok(out.includes(SUBADDRESS_EXPLANATION), "the page names the subaddress mistake");
  assert.ok(
    /<button[^>]*type="submit"[^>]*disabled/.test(out) || /<button[^>]*disabled[^>]*type="submit"/.test(out),
    "Apply is disabled while the address is a subaddress",
  );
  assert.deepEqual(await submitted(inst), [], "the page stops the submit before it reaches the host");
  restore();
});

test("a primary address pasted clean shows no complaint (#4352)", async () => {
  const { inst, restore } = await appOn([stateFor("setup")]);
  paste(inst, PRIMARY);
  const out = renderToString(inst.render());
  assert.ok(out.includes(PRIMARY_OK));
  assert.ok(!out.includes(SUBADDRESS_EXPLANATION));
  restore();
});

for (const [label, suffix] of [
  ["a trailing space", " "],
  ["a trailing newline", "\n"],
  ["a trailing CRLF", "\r\n"],
]) {
  test(`${label} pasted after a primary address reads valid on the page and submits the trimmed address (#4352, #4735)`, async () => {
    const { inst, restore } = await appOn([stateFor("setup")]);
    paste(inst, `${PRIMARY}${suffix}`);
    const out = renderToString(inst.render());
    assert.ok(out.includes(PRIMARY_OK), "the page judges the trimmed value");
    const requests = await submitted(inst);
    assert.equal(requests.length, 1);
    const config = JSON.parse(new URLSearchParams(requests[0].body).get("config"));
    assert.equal(config.monero.wallet_address, PRIMARY);
    restore();
  });
}
