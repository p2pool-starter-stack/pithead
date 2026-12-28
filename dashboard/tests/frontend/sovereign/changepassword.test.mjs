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
  json: async () => (typeof body === "string" ? JSON.parse(body) : body),
  text: async () => (typeof body === "string" ? body : JSON.stringify(body)),
});

const CHANGE = "/api/auth/change-password";
const RESULT = "/api/control/result?id=rid-1";
const LOGIN = "/api/auth/login";
const COMMITTING = [202, { id: "rid-1", status: "committing" }];
const PENDING = [202, { id: "rid-1", status: "pending" }];
const DROP = new TypeError("Failed to fetch");

function host(script) {
  const calls = [];
  const bodies = [];
  const fetchStub = async (url, opts) => {
    calls.push(url);
    if (opts?.body) bodies.push(JSON.parse(opts.body));
    const queue = script[url];
    assert.ok(queue?.length, `unexpected request ${url}`);
    const next = queue.length > 1 ? queue.shift() : queue[0];
    if (next instanceof Error) throw next;
    return response(...next);
  };
  return { calls, bodies, fetchStub, count: (url) => calls.filter((c) => c === url).length };
}

test("submitChangePassword: posts current, new and confirm with the control header", async () => {
  const calls = [];
  await withStubs(
    async (url, opts) => {
      calls.push([url, opts]);
      return response(200, { status: "rejected", error: "no" });
    },
    () => submitChangePassword(CURRENT, NEW, NEW),
  );
  assert.equal(calls.length, 1);
  assert.equal(calls[0][0], CHANGE);
  assert.equal(calls[0][1].headers["X-Pithead-Control"], "1");
  assert.deepEqual(JSON.parse(calls[0][1].body), { current: CURRENT, new: NEW, confirm: NEW });
});

test("submitChangePassword: watches the commit until the preview result is replaced", async () => {
  const stub = host({
    [CHANGE]: [COMMITTING],
    [RESULT]: [
      DROP,
      [502, ""],
      [202, { status: "pending" }],
      [200, { status: "previewed" }],
      [200, "{"],
      [200, { status: "applied" }],
    ],
  });
  const out = await withStubs(stub.fetchStub, () => submitChangePassword(CURRENT, NEW, NEW));
  assert.equal(out.status, "applied");
  assert.equal(stub.count(RESULT), 6);
});

test("submitChangePassword: a slow preview is continued under its own id", async () => {
  const stub = host({
    [CHANGE]: [PENDING, COMMITTING],
    [RESULT]: [
      [202, { status: "pending" }],
      [200, { status: "previewed" }],
      [200, { status: "previewed" }],
      [200, { status: "previewed" }],
      [200, { status: "applied" }],
    ],
  });
  const out = await withStubs(stub.fetchStub, () => submitChangePassword(CURRENT, NEW, NEW));
  assert.equal(out.status, "applied");
  assert.deepEqual(
    stub.bodies.map((body) => body.id),
    [undefined, "rid-1"],
  );
});

test("submitChangePassword: a rejected preview is not posted again", async () => {
  const stub = host({
    [CHANGE]: [PENDING],
    [RESULT]: [[200, { status: "rejected", error: "host says no" }]],
  });
  const out = await withStubs(stub.fetchStub, () => submitChangePassword(CURRENT, NEW, NEW));
  assert.equal(out.error, "host says no");
  assert.equal(stub.count(CHANGE), 1);
});

test("signBackIn: rides out the proxy restart", async () => {
  const stub = host({
    [LOGIN]: [DROP, [502, ""], [503, ""], [200, {}]],
  });
  assert.equal(await withStubs(stub.fetchStub, () => signBackIn("admin", NEW)), true);
  assert.equal(stub.count(LOGIN), 4);
});

test("signBackIn: stops after three refusals, inside the login rate limit", async () => {
  const stub = host({ [LOGIN]: [[401, {}]] });
  assert.equal(await withStubs(stub.fetchStub, () => signBackIn("admin", NEW)), false);
  assert.equal(stub.count(LOGIN), 3);
});

test("signBackIn: stops at once on any other answer", async () => {
  const stub = host({ [LOGIN]: [[429, "Too many"]] });
  assert.equal(await withStubs(stub.fetchStub, () => signBackIn("admin", NEW)), false);
  assert.equal(stub.count(LOGIN), 1);
});

function form({ username = "admin", writable, state = {} } = {}) {
  const component = new ChangePassword({ username, writable });
  component.setState = (update) => Object.assign(component.state, update);
  Object.assign(component.state, { current: CURRENT, next: NEW, confirm: NEW }, state);
  return component;
}

async function submit(script) {
  const stub = host(script);
  const component = form();
  await withStubs(stub.fetchStub, () => component.submit({ preventDefault() {} }));
  return { stub, state: component.state };
}

const AFTER_SUBMIT = {
  "an applied result": { [CHANGE]: [COMMITTING], [RESULT]: [[200, { status: "applied" }]] },
  "a 401 after the session epoch rotates": {
    [CHANGE]: [COMMITTING],
    [RESULT]: [DROP, [401, "Authentication required."]],
  },
  "a dropped request": { [CHANGE]: [DROP] },
  "a gateway error for the request": { [CHANGE]: [[502, ""]] },
};

for (const [name, script] of Object.entries(AFTER_SUBMIT)) {
  test(`the form signs back in with the new password after ${name}`, async () => {
    const { stub, state } = await submit({ ...script, [LOGIN]: [DROP, [200, {}]] });
    assert.equal(state.phase, "done");
    assert.equal(state.next, "");
    assert.equal(stub.calls.at(-1), LOGIN);
    assert.equal(stub.bodies.at(-1).password, NEW);
  });
}

test("the form says an unconfirmed change could not be confirmed", async () => {
  const { state } = await submit({ [CHANGE]: [DROP], [LOGIN]: [[401, {}]] });
  assert.equal(state.phase, "form");
  assert.match(state.error, /could not be confirmed/);
});

test("the form says an applied change could not sign back in", async () => {
  const { state } = await submit({
    [CHANGE]: [COMMITTING],
    [RESULT]: [[200, { status: "applied" }]],
    [LOGIN]: [[401, {}]],
  });
  assert.match(state.error, /password changed, but signing back in failed/);
});

test("the form gives up on a commit the host never reports", async () => {
  const { stub, state } = await submit({
    [CHANGE]: [COMMITTING],
    [RESULT]: [[200, { status: "previewed" }]],
  });
  assert.match(state.error, /could not be confirmed/);
  assert.equal(stub.count(LOGIN), 0);
});

for (const [name, answer, shown] of [
  ["a wrong current password", [401, { error: "The current password is incorrect." }], /current password is incorrect/],
  ["a plain-text rate limit", [429, "Too many password attempts. Try again shortly."], /Try again shortly/],
  ["an unexplained refusal", [200, { status: "rejected" }], /was not applied/],
]) {
  test(`the form shows ${name} and skips sign-in`, async () => {
    const { stub, state } = await submit({ [CHANGE]: [answer] });
    assert.deepEqual(stub.calls, [CHANGE]);
    assert.equal(state.phase, "form");
    assert.match(state.error, shown);
    assert.equal(state.current, "");
  });
}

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

test("the form stays up while working and hides its fields once the session is unusable", () => {
  const idle = renderToString(form({ writable: false }).render());
  assert.match(idle, /needs an active session/);
  assert.doesNotMatch(idle, /Current password/);
  const working = renderToString(form({ writable: false, state: { phase: "working" } }).render());
  assert.match(working, /Current password/);
  assert.match(working, /Changing/);
  const done = renderToString(form({ writable: false, state: { phase: "done" } }).render());
  assert.match(done, /Password changed/);
});

test("the form says plainly that the password is also the console root login", () => {
  const out = renderToString(new ChangePassword({ username: "admin" }).render());
  assert.match(out, /also the console root login/);
  assert.match(out, /Current password/);
  assert.match(out, /New password again/);
});
