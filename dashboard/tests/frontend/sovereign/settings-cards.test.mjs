import assert from "node:assert/strict";
import { test } from "node:test";
import { UpgradeControl } from "../../../mining_dashboard/web/static/config/configview.mjs";
import {
  BackupCard,
  maskAddress,
  PayoutCard,
  UpdatesCard,
} from "../../../mining_dashboard/web/static/sovereign/settings-cards.mjs";
import { SettingsPage } from "../../../mining_dashboard/web/static/sovereign/settings.mjs";
import { OsUpdateControl } from "../../../mining_dashboard/web/static/system/osupdate.mjs";
import { renderToString } from "../helpers/render.mjs";

const update = { available: true, latest: "v9.9.9" };

test("payout addresses are shown shortened and an unset one says so", () => {
  const address = `48${"a".repeat(85)}ZZZZZZZZ`;
  assert.equal(maskAddress(address), "48aaaaaa…ZZZZZZZZ");
  assert.equal(maskAddress(""), "Not set");
  assert.equal(maskAddress(undefined), "Not set");
  assert.equal(maskAddress("your_monero_wallet_address"), "Not set");
  assert.equal(maskAddress("your_tari_wallet_address"), "Not set");
});

test("the payout card reads only on a writable, visible page and offers no input", () => {
  for (const props of [
    { writable: false, active: true },
    { writable: true, active: false },
  ])
    assert.doesNotMatch(renderToString(PayoutCard(props)), /Reading the payout/);
  const out = renderToString(PayoutCard({ writable: true, active: true }));
  assert.match(out, /Reading the payout addresses/);
  assert.match(out, /advanced=payout/);
  assert.doesNotMatch(out, /<input|<textarea|<button/);
});

test("the update button exists only when an update does", () => {
  const diy = (extra) => renderToString(UpdatesCard({ state: { control_enabled: true, ...extra } }));
  assert.match(diy({ update }), /Update Pithead\s*<\/button>/);
  assert.doesNotMatch(diy({ update: null }), /<button/);
  assert.match(diy({ update: null }), /does not confirm/);
  assert.doesNotMatch(diy({ update, control_enabled: false }), /<button/);
  const appliance = (extra) => diy({ os_update: { step: "idle" }, ...extra });
  assert.doesNotMatch(appliance({ update: null }), /<button/);
  assert.match(appliance({ update }), /Update Pithead\s*<\/button>/);
  assert.match(appliance({ os_update: { step: "reboot-pending" } }), /Update Pithead\s*<\/button>/);
});

test("a finished upgrade keeps its result after the update stops being offered", () => {
  const control = new UpgradeControl({ update: null, enabled: true });
  control.state = { phase: "done", version: "v9.9.9", result: { status: "upgraded" } };
  assert.match(renderToString(control.render()), /Upgraded to v9\.9\.9/);
});

test("a hidden page holds no update dialog open", () => {
  const diy = new UpgradeControl({ update, enabled: true, active: false });
  diy.state = { phase: "confirm", confirmText: "" };
  assert.doesNotMatch(renderToString(diy.render()), /<dialog/);
  const os = new OsUpdateControl({ os: { step: "idle" }, update, enabled: true, active: false });
  os.state = { ...os.state, phase: "idle" };
  assert.doesNotMatch(renderToString(os.render()), /<dialog/);
});

test("the backup card offers Back up now only with the control channel on", () => {
  const card = (state) => renderToString(BackupCard({ state }));
  assert.match(card({ control_enabled: true }), /Back up now/);
  assert.doesNotMatch(card({ control_enabled: false }), /<button/);
  assert.doesNotMatch(card(null), /<button/);
});

test("the settings page opens with the payout, update and backup cards", () => {
  const out = renderToString(new SettingsPage({ state: { control_enabled: true } }).render());
  assert.match(out, /Where you get paid[\s\S]*>Updates<[\s\S]*>Backup<[\s\S]*LAN access/);
});
