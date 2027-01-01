import assert from "node:assert/strict";
import { test } from "node:test";

import { App } from "../../../mining_dashboard/web/static/app/components.mjs";
import { Header } from "../../../mining_dashboard/web/static/app/header.mjs";
import { OsUpdateControl } from "../../../mining_dashboard/web/static/system/osupdate.mjs";
import {
  BACK_KEY,
  PowerBackBanner,
  PowerControl,
} from "../../../mining_dashboard/web/static/system/power.mjs";
import { clone } from "../harness.mjs";
import { renderToString } from "../helpers/render.mjs";
import {
  buttons,
  confirmed,
  control,
  find,
  html,
  json,
  openModal,
  SHUT_DOWN,
  SHUTDOWN_COPY,
  states,
  submitted,
  withHost,
} from "./power-helpers.mjs";

test("an appliance offers both buttons in the System update modal", () => {
  const out = renderToString(openModal({ step: "idle" }).render());
  assert.match(out, /aria-modal="true"[\s\S]*Reboot machine[\s\S]*Shut down machine/);
});

test("DIY and a disabled control channel render no power control", () => {
  assert.equal(renderToString(new OsUpdateControl({ os: null, enabled: true }).render()), "");
  const state = clone();
  state.control_enabled = true;
  state.os_update = null;
  const diy = renderToString(Header({ state }));
  assert.doesNotMatch(diy, /System update|OS updates|Reboot machine|Shut down machine/);
  const props = { os: { step: "idle" }, enabled: false };
  const off = new OsUpdateControl(props);
  off.props = props;
  assert.equal(off.render(), null);
});

test("the buttons stay in the update modal and appear nowhere else on the page", () => {
  const state = clone();
  state.control_enabled = true;
  state.os_update = { step: "idle" };
  const page = renderToString({
    type: App,
    props: { state, ui: { view: "dashboard" }, connected: true },
  });
  assert.doesNotMatch(page, /Reboot machine|Shut down machine/);
});

test("a saved update step disables both buttons and says why", () => {
  const reasons = {
    downloading: /download is in progress/,
    installing: /is installing/,
    "reboot-pending": /waiting for its reboot/,
  };
  for (const [step, reason] of Object.entries(reasons)) {
    const c = control({ step });
    assert.deepEqual(
      buttons(c).map((b) => b.props.disabled),
      [true, true],
      step,
    );
    assert.match(html(c), reason, step);
  }
  assert.deepEqual(
    buttons(control()).map((b) => b.props.disabled),
    [false, false],
  );
});

test("an update request in flight disables both buttons", () => {
  for (const phase of ["checking", "downloading", "verifying", "installing"]) {
    const c = control({ step: "idle" }, { phase });
    assert.deepEqual(
      buttons(c).map((b) => b.props.disabled),
      [true, true],
      phase,
    );
    assert.match(html(c), /update request is in progress/, phase);
  }
});

test("while the update is verifying the buttons are not offered", () => {
  assert.equal(buttons(control({ step: "verifying" })).length, 0);
  assert.equal(buttons(control({ step: "idle" }, { phase: "slot-verifying" })).length, 0);
  assert.equal(buttons(control({ step: "idle" }, { phase: "rebooting" })).length, 0);
  assert.equal(buttons(control({ step: "idle" }, { phase: "error" })).length, 0);
});

test("each action confirms with its own typed word and warning", () => {
  for (const [action, word, copy] of [
    ["power-reboot", "REBOOT", "Mining pauses until the machine is back."],
    ["power-shutdown", "SHUTDOWN", SHUTDOWN_COPY],
  ]) {
    const c = control();
    c.choose(action);
    assert.ok(html(c).includes(copy), action);
    assert.doesNotMatch(html(c), /UPDATE-BODY/);
    const go = () => buttons(c).at(-1).props.disabled;
    for (const typed of ["", word.toLowerCase(), action === "power-reboot" ? "SHUTDOWN" : "REBOOT"]) {
      c.state.confirm = typed;
      assert.equal(go(), true, `${action} ${typed}`);
    }
    c.state.confirm = word;
    assert.equal(go(), false, action);
  }
});

test("nothing is posted without the typed word or while a step blocks", async () => {
  await withHost(
    () => assert.fail("no request expected"),
    async (host) => {
      await confirmed(control(), "power-shutdown", "REBOOT");
      await confirmed(control({ step: "installing" }), "power-reboot", "REBOOT");
      assert.equal(host.calls.length, 0);
    },
  );
});

test("reboot reloads only once the machine answers from a new boot", async () => {
  let polls = 0;
  await withHost(
    (url) => {
      if (submitted(url)) return submitted(url);
      if (url.startsWith("/api/control/result")) return json({ status: "rebooting" });
      polls++;
      if (polls <= 3) return json({ os_update: { step: "idle", boot_id: "boot-1" } });
      if (polls === 4) throw new TypeError("offline");
      if (polls === 5) return json({}, 502);
      return json({ os_update: { step: "idle", boot_id: "boot-2" } });
    },
    async (host) => {
      const c = control();
      await confirmed(c, "power-reboot", "REBOOT");
      assert.equal(states(host), 6);
      assert.equal(host.reloads, 1);
      assert.equal(host.store.get(BACK_KEY), "1");
      const post = host.calls[0];
      assert.equal(post.opts.headers["X-Pithead-Control"], "1");
      assert.deepEqual(JSON.parse(post.opts.body), { action: "power-reboot", confirm: "REBOOT" });
      assert.match(html(c), /Restarting the machine/);
      assert.equal(c.locks.at(-1), true);
    },
  );
});

for (const status of ["failed", "rejected"]) {
  test(`a reboot the host reports as ${status} shows its reason and stops polling`, async () => {
    await withHost(
      (url) => {
        if (submitted(url)) return submitted(url);
        if (url.startsWith("/api/control/result"))
          return json({ status, error: "systemctl reboot failed" });
        return json({ os_update: { boot_id: "boot-1" } });
      },
      async (host) => {
        const c = control();
        await confirmed(c, "power-reboot", "REBOOT");
        assert.match(html(c), /systemctl reboot failed/);
        assert.equal(states(host), 1);
        assert.equal(host.reloads, 0);
        assert.equal(c.locks.at(-1), false);
      },
    );
  });
}

test("shutdown ends on the terminal message and never polls to reconnect", async () => {
  await withHost(
    (url) => submitted(url),
    async (host) => {
      const c = control(undefined, { poll: async () => ({ status: "shutting-down" }) });
      await confirmed(c, "power-shutdown", "SHUTDOWN");
      assert.ok(html(c).includes(SHUT_DOWN));
      assert.equal(buttons(c).length, 0);
      assert.equal(states(host), 0);
      assert.equal(host.reloads, 0);
      assert.equal(c.locks.at(-1), true);
    },
  );
});

test("a shutdown whose answer is lost says it was not confirmed and stops polling", async () => {
  const { pollOsResult } = await import(
    "../../../mining_dashboard/web/static/system/osupdate.mjs"
  );
  await withHost(
    (url) => {
      if (submitted(url)) return submitted(url);
      throw new TypeError("offline");
    },
    async (host) => {
      const c = control(undefined, { poll: pollOsResult });
      await confirmed(c, "power-shutdown", "SHUTDOWN");
      assert.match(html(c), /stopped answering before the host confirmed the shutdown/);
      assert.ok(!html(c).includes(SHUT_DOWN));
      assert.equal(host.calls.length, 6);
      assert.equal(c.locks.at(-1), true);
    },
  );
});

test("a queued request outlasts long waits and scattered lost polls, then shows the refusal", async () => {
  const { pollOsResult } = await import(
    "../../../mining_dashboard/web/static/system/osupdate.mjs"
  );
  let polls = 0;
  await withHost(
    (url) => {
      if (submitted(url)) return submitted(url);
      polls += 1;
      if (polls > 60) return json({ status: "rejected", error: "the machine is busy" });
      if (polls % 5) throw new TypeError("offline");
      return json({ status: "pending" }, 202);
    },
    async () => {
      const c = control(undefined, { poll: pollOsResult });
      await confirmed(c, "power-shutdown", "SHUTDOWN");
      assert.match(html(c), /the machine is busy/);
    },
  );
});

test("a step that starts blocking disables the open confirm pane and says why", () => {
  const c = control();
  c.choose("power-reboot");
  c.state.confirm = "REBOOT";
  assert.equal(buttons(c).at(-1).props.disabled, false);
  c.props.os = { step: "installing", boot_id: "boot-1" };
  assert.equal(buttons(c).at(-1).props.disabled, true);
  assert.match(html(c), /An OS update is installing\./);
});

test("a host refusal shows its reason instead of either post-action page", async () => {
  for (const [action, word] of [
    ["power-reboot", "REBOOT"],
    ["power-shutdown", "SHUTDOWN"],
  ]) {
    await withHost(
      (url) => submitted(url),
      async (host) => {
        const c = control(undefined, {
          poll: async () => ({ status: "rejected", error: "a power action is already in flight" }),
        });
        await confirmed(c, action, word);
        assert.match(html(c), /a power action is already in flight/, action);
        assert.doesNotMatch(html(c), /shut down\.|Restarting/, action);
        assert.equal(states(host), 0, action);
        assert.equal(c.locks.at(-1), false, action);
      },
    );
  }
});

test("a host that never answers is an error, not a shutdown", async () => {
  await withHost(
    (url) => submitted(url),
    async () => {
      const c = control(undefined, {
        poll: async () => {
          throw new Error("Timed out waiting for the host runner");
        },
      });
      await confirmed(c, "power-shutdown", "SHUTDOWN");
      assert.match(html(c), /Timed out waiting/);
      assert.doesNotMatch(html(c), /has shut down/);
    },
  );
});

test("the update modal cannot be closed while a power action holds it", () => {
  const c = openModal({ step: "idle" });
  let closed = 0;
  c.modalRef.current = { close: () => closed++ };
  const child = find(c.render(), (v) => v.type === PowerControl);
  child.props.lock(true);
  c.cancel();
  assert.equal(closed, 0);
  child.props.lock(false);
  c.cancel();
  assert.equal(closed, 1);
});

test("the reload is followed by a machine-is-back notice until dismissed", async () => {
  await withHost(
    () => assert.fail("no request expected"),
    async (host) => {
      assert.equal(PowerBackBanner(), null);
      host.store.set(BACK_KEY, "1");
      const banner = PowerBackBanner();
      assert.match(renderToString(banner), /The machine is back after the reboot\./);
      const node = { style: {} };
      find(banner, (v) => v.type === "button").props.onClick({
        target: { closest: () => node },
      });
      assert.equal(node.style.display, "none");
      assert.equal(PowerBackBanner(), null);
    },
  );
});
