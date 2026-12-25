import assert from "node:assert/strict";
import { test } from "node:test";

import { BASE, clone, renderApp } from "../harness.mjs";

const DEV = {
  text: "dev@a1b2c3d",
  title: "Dev build (main)",
  dev: true,
  footer_commit: "a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4e5f6a1b2",
  footer_branch: "topic-branch",
  footer_version: "9.8.7",
  footer_build_time: "2026-01-15T10:30:00Z",
  footer_kind: "appliance debug",
  footer_slot: "B",
};

const withVersion = (version) => renderApp({ state: { ...clone(BASE), version } });

test("dev builds render every footer field", () => {
  const out = withVersion(DEV);
  const footer = out.slice(out.indexOf('class="dev-footer"'));
  assert.notEqual(out.indexOf('class="dev-footer"'), -1);
  for (const [key, value] of Object.entries(DEV)) {
    if (key.startsWith("footer_")) assert.ok(footer.includes(value), key);
  }
});

test("release builds render no dev footer", () => {
  const out = withVersion({ ...DEV, text: "v9.8.7", dev: false });
  assert.ok(!out.includes("dev-footer"));
});

test("absent optional fields render no line", () => {
  const { footer_slot, footer_branch, ...rest } = DEV;
  const out = withVersion(rest);
  assert.ok(out.includes("dev-footer"));
  assert.ok(!out.includes("Slot:"));
  assert.ok(!out.includes("Branch:"));
});
