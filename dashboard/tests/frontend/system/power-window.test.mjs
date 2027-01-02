import assert from "node:assert/strict";
import { test } from "node:test";

import { installFreshness } from "../../../mining_dashboard/web/static/app/freshness.mjs";
import { pollOsResult } from "../../../mining_dashboard/web/static/system/osupdate.mjs";
import {
  buttons,
  confirmed,
  control,
  html,
  json,
  SHUT_DOWN,
  states,
  submitted,
  withHost,
} from "./power-helpers.mjs";

function freshPage() {
  const page = { reloads: 0 };
  const fresh = installFreshness({
    reload: () => page.reloads++,
    store: { getItem: () => null, setItem() {} },
    fetchFn: async () => ({ ok: false }),
    sleep: () => new Promise(() => {}),
  });
  page.updated = () => {
    fresh.goodPoll("v1");
    fresh.goodPoll("v2");
  };
  return page;
}

const click = (c, label) =>
  buttons(c)
    .find((b) => b.props.children === label)
    .props.onClick();

test("a dashboard that never comes back is an error that frees the window", async () => {
  await withHost(
    (url) => {
      if (submitted(url)) return submitted(url);
      throw new TypeError("offline");
    },
    async (host) => {
      const c = control();
      await confirmed(c, "power-reboot", "REBOOT");
      assert.equal(states(host), 900);
      assert.match(html(c), /The dashboard has not come back\. Check the machine/);
      assert.doesNotMatch(html(c), /Restarting the machine/);
      assert.equal(c.locks.at(-1), false);
      assert.equal(host.reloads, 0);
    },
  );
});

for (const status of [502, 503, 504]) {
  test(`a proxy answering ${status} counts as a lost shutdown answer`, async () => {
    await withHost(
      (url) => submitted(url) || json({}, status),
      async (host) => {
        const c = control(undefined, { poll: pollOsResult });
        await confirmed(c, "power-shutdown", "SHUTDOWN");
        assert.match(html(c), /stopped answering before the host confirmed the shutdown/);
        assert.ok(!html(c).includes(SHUT_DOWN));
        assert.equal(host.calls.length, 6);
      },
    );
  });
}

test("the window stays free on the buttons, the confirm pane and an error", async () => {
  await withHost(
    (url) => submitted(url),
    async () => {
      const c = control(undefined, {
        poll: async () => ({ status: "rejected", error: "the machine is busy" }),
      });
      c.choose("power-reboot");
      assert.equal(c.locks.at(-1), false);
      click(c, "Cancel");
      assert.equal(c.locks.at(-1), false);
      await confirmed(c, "power-reboot", "REBOOT");
      assert.equal(c.locks.at(-1), false);
      click(c, "Back");
      assert.equal(c.locks.at(-1), false);
      assert.deepEqual(
        buttons(c).map((b) => b.props.disabled),
        [false, false],
      );
    },
  );
});

test("a request being sent locks the window, disables the buttons and holds a reload", async () => {
  const page = freshPage();
  await withHost(
    (url) => submitted(url),
    async () => {
      let sending;
      const c = control(undefined, {
        poll: async () => {
          page.updated();
          sending = {
            html: html(c),
            disabled: buttons(c).map((b) => b.props.disabled),
            locked: c.locks.at(-1),
            reloads: page.reloads,
          };
          return { status: "rejected", error: "the machine is busy" };
        },
      });
      await confirmed(c, "power-reboot", "REBOOT");
      assert.match(sending.html, /A power request is in progress\./);
      assert.deepEqual(sending.disabled, [true, true]);
      assert.equal(sending.locked, true);
      assert.equal(sending.reloads, 0);
      assert.equal(page.reloads, 1);
    },
  );
});

test("a rebooting machine holds the automatic page reload", async () => {
  const page = freshPage();
  let seen;
  await withHost(
    (url) => {
      if (submitted(url)) return submitted(url);
      page.updated();
      seen = page.reloads;
      return json({ os_update: { boot_id: "boot-2" } });
    },
    async () => {
      await confirmed(control(), "power-reboot", "REBOOT");
      assert.equal(seen, 0);
    },
  );
});
