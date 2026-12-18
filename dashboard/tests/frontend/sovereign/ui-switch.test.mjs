import assert from "node:assert/strict";
import { test } from "node:test";
import { LanAccessPanel, SettingsPage } from "../../../mining_dashboard/web/static/sovereign/settings.mjs";
import {
  UI_CHOICES,
  UI_KEY,
  UiSwitchPanel,
} from "../../../mining_dashboard/web/static/sovereign/ui-switch.mjs";
import { renderToString } from "../helpers/render.mjs";

function panel(ui, { confirmKeys = [UI_KEY], props = {} } = {}) {
  const component = new UiSwitchPanel({ onDirtyChange: () => {}, ...props });
  component.setState = (update) => Object.assign(component.state, update);
  const cfg = { dashboard: ui === undefined ? {} : { ui } };
  const text = JSON.stringify(cfg, null, 2);
  Object.assign(component.state, {
    phase: "form",
    cfg,
    candidate: JSON.parse(text),
    pristine: text,
    editText: text,
    confirmKeys,
    editableKeys: [],
    approvalKeys: [],
    defaultKeys: [],
  });
  return component;
}

function requests(fetcher, run) {
  const original = { fetch: globalThis.fetch, setTimeout: globalThis.setTimeout };
  globalThis.fetch = fetcher;
  globalThis.setTimeout = (fn) => {
    fn();
    return 0;
  };
  return run().finally(() => Object.assign(globalThis, original));
}

const response = (status, body) => ({
  status,
  ok: status >= 200 && status < 300,
  text: async () => (body === undefined ? "" : JSON.stringify(body)),
  json: async () => body,
});

test("the choices are the two UIs, each at its fixed path", () => {
  assert.deepEqual(
    UI_CHOICES.map(({ value, href }) => [value, href]),
    [
      ["sovereign", "/ui/sovereign"],
      ["legacy", "/ui/legacy"],
    ],
  );
});

test("an unset key shows the Sovereign UI as current and links the legacy UI", () => {
  const out = renderToString(panel(undefined).render());
  assert.match(out, /<option value="sovereign" selected/);
  assert.match(out, /href="\/ui\/legacy"/);
  assert.doesNotMatch(out, /href="\/ui\/sovereign"/);
  assert.doesNotMatch(out, /Review and apply/);
});

test("the legacy UI as current links back to the Sovereign UI", () => {
  const out = renderToString(panel("legacy").render());
  assert.match(out, /<option value="legacy" selected/);
  assert.match(out, /href="\/ui\/sovereign"/);
  assert.doesNotMatch(out, /href="\/ui\/legacy"/);
});

test("choosing the other UI previews dashboard.ui through the control path and commits once", async () => {
  for (const [from, to] of [
    ["sovereign", "legacy"],
    ["legacy", "sovereign"],
  ]) {
    const component = panel(from);
    component.onFieldEdit({ key: UI_KEY, type: "select" }, to);
    assert.match(renderToString(component.render()), /Review and apply change/);
    await requests(async (url, options) => {
      if (url === "/api/control/preview") {
        assert.equal(options.headers["X-Pithead-Control"], "1");
        assert.equal(JSON.parse(options.body).config.dashboard.ui, to);
        return response(200, { id: "u1", status: "previewed", changes: [{ msg: UI_KEY }] });
      }
      if (url === "/api/control/commit") {
        assert.deepEqual(JSON.parse(options.body), { id: "u1" });
        return response(200, { id: "u1", status: "applied" });
      }
      throw new Error(`unexpected request ${url}`);
    }, async () => {
      await component.save();
      assert.equal(component.state.phase, "confirm");
      await component.commit();
      assert.equal(component.state.phase, "done");
    });
    const done = renderToString(component.render());
    assert.match(done, /restarts to serve the new interface/);
    assert.match(done, /Back to the setting/);
  }
});

test("choosing the current value again hides apply", () => {
  const component = panel("sovereign");
  component.onFieldEdit({ key: UI_KEY, type: "select" }, "legacy");
  component.onFieldEdit({ key: UI_KEY, type: "select" }, "sovereign");
  assert.equal(component.state.editText, component.state.pristine);
  assert.doesNotMatch(renderToString(component.render()), /Review and apply/);
});

test("a host that does not list the key leaves the select disabled", () => {
  const out = renderToString(panel("sovereign", { confirmKeys: [] }).render());
  assert.match(out, /disabled/);
  assert.match(out, /does not permit/);
});

test("a rejected preview keeps the form and shows the host reason", async () => {
  const component = panel("sovereign");
  component.onFieldEdit({ key: UI_KEY, type: "select" }, "legacy");
  await requests(
    () => response(200, { id: "u2", status: "rejected", error: "the host runner is busy" }),
    () => component.save(),
  );
  assert.equal(component.state.phase, "form");
  assert.match(renderToString(component.render()), /host runner is busy/);
});

test("leaving the page clears the unsaved-changes flag", () => {
  const flags = [];
  panel("sovereign", { props: { onDirtyChange: (dirty) => flags.push(dirty) } }).componentWillUnmount();
  assert.deepEqual(flags, [false]);
});

test("the settings page offers the Dashboard UI group only on a controllable session", () => {
  const writable = renderToString(new SettingsPage({ state: { control_enabled: true } }).render());
  assert.match(writable, /<h2 id="ui-switch-title">Dashboard UI<\/h2>/);
  assert.match(writable, /Reading the host&#39;s current setting|Reading the host's current setting/);
  const readOnly = renderToString(new SettingsPage({ state: { control_enabled: false } }).render());
  assert.match(readOnly, /ui-switch-title/);
  assert.doesNotMatch(readOnly, /Reading the host/);
});

function findAll(node, type, found = []) {
  if (Array.isArray(node)) for (const child of node) findAll(child, type, found);
  else if (node && typeof node === "object") {
    if (node.type === type) found.push(node);
    findAll(node.props?.children, type, found);
  }
  return found;
}

test("the LAN and UI panels report unsaved changes under separate keys", () => {
  const reports = [];
  const page = new SettingsPage({
    state: { control_enabled: true },
    onDirtyChange: (key, dirty) => reports.push([key, dirty]),
  });
  const tree = page.render();
  const [lan] = findAll(tree, LanAccessPanel);
  const [ui] = findAll(tree, UiSwitchPanel);
  lan.props.onDirtyChange(true);
  ui.props.onDirtyChange(false);
  assert.deepEqual(reports, [
    ["lan", true],
    ["ui", false],
  ]);
});

test("a LAN apply remounts the UI panel so its snapshot is read again", () => {
  const page = new SettingsPage({ state: { control_enabled: true } });
  page.setState = (update) => Object.assign(page.state, update);
  const before = findAll(page.render(), UiSwitchPanel)[0].key;
  findAll(page.render(), LanAccessPanel)[0].props.onApplied();
  assert.notEqual(findAll(page.render(), UiSwitchPanel)[0].key, before);
});
