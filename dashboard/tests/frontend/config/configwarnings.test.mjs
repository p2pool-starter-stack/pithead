// The Configuration view's inline warnings (configwarnings.mjs, #2367): each high-consequence
// field names its cost in the form before any preview round-trip.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";

import { buildSections } from "../../../mining_dashboard/web/static/config/configlogic.mjs";
import { PreviewModal } from "../../../mining_dashboard/web/static/config/configview.mjs";
import { renderToString } from "../helpers/render.mjs";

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

const sharedWarning = readFileSync(
  new URL("../../../mining_dashboard/config/view-key-remote-warning.txt", import.meta.url),
  "utf8",
).trim();
const viewKeyField = (cfg, warning = sharedWarning) =>
  buildSections(cfg, { viewKeyWarning: warning })
    .flatMap((s) => s.fields)
    .find((f) => f.key === "monero.view_key");

test("Payouts carries the shared view-key warning only while a view key meets a remote node (#4787)", () => {
  const secret = { __secret__: true };
  assert.equal(viewKeyField({ monero: { mode: "remote", view_key: secret } }).warning, sharedWarning);
  assert.equal(viewKeyField({ monero: { mode: "remote", view_key: "a".repeat(64) } }).warning, sharedWarning);
  assert.equal(viewKeyField({ monero: { mode: "local", view_key: secret } }).warning, undefined);
  assert.equal(viewKeyField({ monero: { mode: "remote", view_key: "" } }).warning, undefined);
  assert.equal(viewKeyField({ monero: { mode: "remote", view_key: secret } }, null).warning, undefined);
});

test("the change preview shows the host's shared warning above the typed APPLY (#4787)", () => {
  const preview = {
    changes: [{ flag: "DEST", key: "MONERO_VIEW_KEY", msg: `Payout view key SET. ${sharedWarning}` }],
    destructive: true,
  };
  const html = renderToString(PreviewModal({ preview, confirmText: "", busy: false }))
    .replaceAll("&#39;", "'")
    .replaceAll("&#x27;", "'");
  assert.ok(html.includes(sharedWarning), "the shared warning text is in the preview");
  assert.ok(html.indexOf(sharedWarning) < html.indexOf("APPLY"), "the warning sits before the APPLY prompt");
});
