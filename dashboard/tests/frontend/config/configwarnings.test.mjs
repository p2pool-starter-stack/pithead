// The Configuration view's inline warnings (configwarnings.mjs, #2367): each high-consequence
// field names its cost in the form before any preview round-trip.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";

import { buildSections } from "../../../mining_dashboard/web/static/config/configlogic.mjs";
import { VIEW_KEY_REMOTE_WARNING } from "../../../mining_dashboard/web/static/config/configwarnings.mjs";

test("buildSections: high-consequence fields carry their inline warning", () => {
  const tg = { bot_token: { __secret__: true }, chat_id: "1111" };
  const cfg = {
    p2pool: { pool: "mini", clearnet: false },
    xvb: { tor: true },
    monero: { wallet_address: "4AAAA", prune: true },
    dashboard: { auth: { password: { __secret__: true } }, host: "box.lan" },
    telegram: tg,
    healthchecks: { ping_url: { __secret__: true } },
  };
  const fields = Object.fromEntries(
    buildSections(cfg)
      .flatMap((s) => s.fields)
      .map((f) => [f.key, f]),
  );
  assert.match(fields["p2pool.pool"].warning, /PPLNS window resets/);
  assert.match(fields["p2pool.clearnet"].warning, /10%.*home IP/);
  assert.match(fields["xvb.tor"].warning, /home IP.*XvB/);
  assert.match(fields["monero.wallet_address"].warning, /payout address/);
  assert.equal(fields["monero.prune"].warning, undefined);
  // #2367: the password and hostname name their consequence before the operator confirms.
  assert.match(fields["dashboard.auth.password"].warning, /logged out|locks this session/);
  assert.match(fields["dashboard.host"].warning, /approval-gated day-two rename/);
  assert.match(fields["dashboard.host"].warning, /Rigs using the old name stop mining/);
  assert.match(fields["dashboard.host"].warning, /Set up again on each rig.*new name/);
  assert.match(fields["telegram.bot_token"].warning, /stops every Telegram alert.*another bot/);
  assert.match(fields["telegram.chat_id"].warning, /stops delivery.*another chat/);
  assert.match(fields["healthchecks.ping_url"].warning, /someone else's check.*goes unnoticed/);
});

const viewKeyWarning = (monero) =>
  buildSections({ monero })
    .flatMap((s) => s.fields)
    .find((f) => f.key === "monero.view_key").warning;

test("the Payouts view-key note is the shared warning, only for a set key on a remote node", () => {
  const url = new URL("../../fixtures/rule-vectors/view-key-remote-warning.txt", import.meta.url);
  assert.equal(VIEW_KEY_REMOTE_WARNING, readFileSync(url, "utf8").trim());
  const secret = { __secret__: true };
  assert.equal(viewKeyWarning({ mode: "remote", view_key: secret }), VIEW_KEY_REMOTE_WARNING);
  assert.equal(viewKeyWarning({ mode: "local", view_key: secret }), undefined);
  assert.equal(viewKeyWarning({ mode: "remote", view_key: "" }), undefined);
});
