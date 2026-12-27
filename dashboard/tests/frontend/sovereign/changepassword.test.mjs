import assert from "node:assert/strict";
import { test } from "node:test";

import {
  ChangePassword,
  signBackIn,
  submitChangePassword,
  validatePasswordChange,
} from "../../../mining_dashboard/web/static/sovereign/changepassword.mjs";
import { renderToString } from "../helpers/render.mjs";

const CURRENT = "correct horse";
const NEW = "a brand new passphrase";

test("validatePasswordChange: accepts a good password", () => {
  assert.equal(validatePasswordChange(CURRENT, NEW, NEW), "");
});

test("validatePasswordChange: refuses a short password", () => {
  assert.match(validatePasswordChange(CURRENT, "short", "short"), /at least 8/);
});

test("validatePasswordChange: refuses an overlong password", () => {
  assert.match(validatePasswordChange(CURRENT, "x".repeat(129), "x".repeat(129)), /at most 128/);
});

test("validatePasswordChange: refuses a password over the 72-byte hash limit", () => {
  assert.match(validatePasswordChange(CURRENT, "é".repeat(37), "é".repeat(37)), /72 bytes/);
});

test("validatePasswordChange: refuses quotes and control characters", () => {
  assert.match(validatePasswordChange(CURRENT, 'pass"word1', 'pass"word1'), /double quotes/);
  assert.match(validatePasswordChange(CURRENT, "pass\x01word1", "pass\x01word1"), /control/);
});

test("validatePasswordChange: refuses reusing the current password and mismatches", () => {
  assert.match(validatePasswordChange(CURRENT, CURRENT, CURRENT), /different/);
  assert.match(validatePasswordChange(CURRENT, NEW, NEW + "!"), /do not match/);
});

function withStubs(fetchStub, run) {
  const original = { fetch: globalThis.fetch, setTimeout: globalThis.setTimeout };
  globalThis.fetch = fetchStub;
  globalThis.setTimeout = (fn) => {
    fn();
    return 0;
  };
  return run().finally(() => Object.assign(globalThis, original));
}

const response = (status, body) => ({
  status,
  ok: status >= 200 && status < 300,
  json: async () => body,
});

test("submitChangePassword: posts current, new and confirm with the control header", async () => {
  const calls = [];
  const out = await withStubs(
    async (url, opts) => {
      calls.push([url, opts]);
      return response(200, { status: "applied" });
    },
    () => submitChangePassword(CURRENT, NEW, NEW),
  );
  assert.equal(out.status, "applied");
  assert.equal(calls.length, 1);
  assert.equal(calls[0][0], "/api/auth/change-password");
  assert.equal(calls[0][1].headers["X-Pithead-Control"], "1");
  assert.deepEqual(JSON.parse(calls[0][1].body), { current: CURRENT, new: NEW, confirm: NEW });
});

test("submitChangePassword: polls a pending result until applied", async () => {
  const urls = [];
  const out = await withStubs(
    async (url) => {
      urls.push(url);
      if (url.startsWith("/api/control/result")) return response(200, { status: "applied" });
      return response(202, { id: "rid-1", status: "pending" });
    },
    () => submitChangePassword(CURRENT, NEW, NEW),
  );
  assert.equal(out.status, "applied");
  assert.ok(urls.some((u) => u === "/api/control/result?id=rid-1"));
});

test("submitChangePassword: a previewed result left uncommitted is retried once", async () => {
  let posts = 0;
  const out = await withStubs(
    async (url) => {
      if (url.startsWith("/api/control/result")) return response(200, { status: "previewed" });
      posts += 1;
      return posts === 1
        ? response(202, { id: "rid-1", status: "pending" })
        : response(200, { status: "applied" });
    },
    () => submitChangePassword(CURRENT, NEW, NEW),
  );
  assert.equal(out.status, "applied");
  assert.equal(posts, 2);
});

test("signBackIn: true only on an ok login", async () => {
  assert.equal(await withStubs(async () => response(200, {}), () => signBackIn("admin", NEW)), true);
  assert.equal(
    await withStubs(async () => response(401, {}), () => signBackIn("admin", NEW)),
    false,
  );
});

function form({ username = "admin", state = {} } = {}) {
  const component = new ChangePassword({ username });
  component.setState = (update) => Object.assign(component.state, update);
  Object.assign(component.state, { current: CURRENT, next: NEW, confirm: NEW }, state);
  return component;
}

test("the form signs back in with the new password after an applied change", async () => {
  const calls = [];
  const component = form();
  await withStubs(
    async (url) => {
      calls.push(url);
      return response(200, url === "/api/auth/login" ? {} : { status: "applied" });
    },
    () => component.submit({ preventDefault() {} }),
  );
  assert.deepEqual(calls, ["/api/auth/change-password", "/api/auth/login"]);
  assert.equal(component.state.phase, "done");
});

test("the form shows the server error and skips sign-in on a wrong current password", async () => {
  const calls = [];
  const component = form();
  await withStubs(
    async (url) => {
      calls.push(url);
      return response(401, { error: "The current password is incorrect." });
    },
    () => component.submit({ preventDefault() {} }),
  );
  assert.deepEqual(calls, ["/api/auth/change-password"]);
  assert.equal(component.state.phase, "form");
  assert.match(component.state.error, /current password is incorrect/);
  assert.equal(component.state.current, "");
});

test("the form blocks a client-side mismatch without calling the server", async () => {
  const component = form({ state: { confirm: NEW + "!" } });
  await withStubs(
    async () => {
      throw new Error("fetch must not be called");
    },
    () => component.submit({ preventDefault() {} }),
  );
  assert.match(component.state.error, /do not match/);
});

test("the form says plainly that the password is also the console root login", () => {
  const out = renderToString(new ChangePassword({ username: "admin" }).render());
  assert.match(out, /also the console root login/);
  assert.match(out, /Current password/);
  assert.match(out, /New password again/);
});
