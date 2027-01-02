import { OsUpdateControl } from "../../../mining_dashboard/web/static/system/osupdate.mjs";
import { PowerControl } from "../../../mining_dashboard/web/static/system/power.mjs";
import { renderToString } from "../helpers/render.mjs";

const ID = "33333333-3333-4333-8333-333333333333";
const SHUTDOWN_COPY =
  "The machine will turn off and will not come back until someone presses its power button. Mining and payouts stop.";
const SHUT_DOWN = "The machine has shut down. It stays off until you press the power button.";
const json = (body, status = 200) => ({
  status,
  ok: status >= 200 && status < 300,
  json: async () => body,
  text: async () => JSON.stringify(body),
});

function find(vnode, match) {
  if (!vnode) return null;
  if (Array.isArray(vnode)) {
    for (const child of vnode) {
      const hit = find(child, match);
      if (hit) return hit;
    }
    return null;
  }
  if (match(vnode)) return vnode;
  return find(vnode.props?.children, match);
}

function control(os = { step: "idle", boot_id: "boot-1" }, extra = {}) {
  const locks = [];
  const props = {
    os,
    phase: "idle",
    children: "UPDATE-BODY",
    lock: (held) => locks.push(held),
    poll: async () => ({ status: "rebooting" }),
    ...extra,
  };
  const c = new PowerControl(props);
  c.props = props;
  c.setState = (patch) => Object.assign(c.state, patch);
  c.locks = locks;
  return c;
}

const html = (c) => renderToString(c.render());
const buttons = (c) => {
  const out = [];
  find(c.render(), (v) => {
    if (v.type === "button") out.push(v);
    return false;
  });
  return out;
};

async function withHost(handler, fn) {
  const saved = {
    fetch: globalThis.fetch,
    setTimeout: globalThis.setTimeout,
    window: globalThis.window,
    sessionStorage: globalThis.sessionStorage,
  };
  const host = { calls: [], reloads: 0, store: new Map() };
  globalThis.fetch = async (url, opts) => {
    host.calls.push({ url, opts });
    return handler(url, opts, host);
  };
  globalThis.setTimeout = (cb) => {
    cb();
    return 0;
  };
  globalThis.window = { location: { reload: () => host.reloads++ } };
  globalThis.sessionStorage = {
    getItem: (k) => host.store.get(k) ?? null,
    setItem: (k, v) => host.store.set(k, v),
    removeItem: (k) => host.store.delete(k),
  };
  try {
    return await fn(host);
  } finally {
    Object.assign(globalThis, saved);
  }
}

const submitted = (url) => (url === "/api/control/power" ? json({ id: ID }, 202) : null);
const states = (host) => host.calls.filter((c) => c.url.startsWith("/api/state")).length;

function confirmed(c, action, word) {
  c.choose(action);
  c.state.confirm = word;
  return c.order();
}

const openModal = (os) => {
  const props = { os, enabled: true };
  const c = new OsUpdateControl(props);
  c.props = props;
  c.state.phase = "idle";
  return c;
};

export {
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
};
