// The wizard's two opt-in mining questions (mining_dashboard/web/static/wizard/wizardmining.mjs):
// merge-mine Tari or not (#1855), join the XvB raffle or not (#1848).
//
// Run with Node's built-in test runner (CI runs exactly this):
//     node --test dashboard/tests/frontend/
//
// Two tiers here on purpose. `tariAnswer` is pure and carries the migration rule, so it is proved
// alone. Everything else is proved through WizardApp's REAL setup form rather than through the
// components in isolation: the defect this replaces was a binding defect — a control that showed
// one answer while the config held another — and a component rendered with hand-made props cannot
// see it. The form's own group is found by its LABEL and its handler is fired, so the assertion
// covers the path an operator's click actually takes.
import assert from "node:assert/strict";
import { test } from "node:test";

import { html } from "../../../mining_dashboard/web/static/app/preact.mjs";
import { WizardApp } from "../../../mining_dashboard/web/static/wizard/wizard.mjs";
import { TariSection, tariAnswer, tariDiskDefault } from "../../../mining_dashboard/web/static/wizard/wizardmining.mjs";
import { renderToString } from "../helpers/render.mjs";

// --- tariAnswer: the migration rule -----------------------------------------------------------

test("tariAnswer shows back the mode that is stored, off included (#1855)", () => {
  assert.equal(tariAnswer("off"), "off");
  assert.equal(tariAnswer("local"), "local");
  assert.equal(tariAnswer("remote"), "remote");
});

test("tariAnswer reads a config that never mentioned Tari as merge-mining, not as declined", () => {
  // THE MIGRATION TRAP. `tari.mode` did not exist before 2.0, and the host still reads a missing
  // key as `local` (lib/pithead/28-parse-and-validate-config.sh). If this said "off", an upgraded
  // 1.x machine would open the wizard, be told it had declined merge-mining, and write that
  // decline back on submit — turning off a payout the operator never asked to stop.
  for (const missing of [undefined, null, "", {}, 0, false]) {
    assert.equal(tariAnswer(missing), "local", `${JSON.stringify(missing)} must not read as off`);
  }
  // "off" is the exact literal the host accepts; a near-miss is not a decline. It stays a yes on
  // screen and the host rejects it on submit, which fails loudly instead of quietly obeying a
  // typo. The sibling that keeps the row above narrow: the same reader still says off for "off".
  for (const near of ["Off", "OFF", " off", "off ", "no", "false", "disabled"]) {
    assert.equal(tariAnswer(near), "local", `${JSON.stringify(near)} is not the literal off`);
  }
  assert.equal(tariAnswer("off"), "off");
});

// --- the form ---------------------------------------------------------------------------------

// The reference config the server merges under every answer, trimmed to the keys these tests
// read. `tari.mode` is "local" here because that is what config.reference.json says and must keep
// saying — the reference is the host's default for an EXISTING config, not the wizard's answer
// for a new machine. Those two being different is the whole point of #1855.
const REF = {
  monero: { wallet_address: "", prune: true, mode: "local" },
  tari: { mode: "local", wallet_address: "", remote: { host: "", grpc_port: 18142 } },
  p2pool: { pool: "mini" },
  xvb: { enabled: true },
};

const clone = (o) => JSON.parse(JSON.stringify(o));

// A WizardApp sitting on the setup form with `cfg`, with setState applied synchronously so a
// fired handler is visible to the next assertion.
function form(cfg) {
  const inst = new WizardApp({});
  inst.setState = (patch) => {
    Object.assign(inst.state, typeof patch === "function" ? patch(inst.state, inst.props) : patch);
  };
  Object.assign(inst.state, {
    stage: "setup",
    cfg,
    reference: REF,
    jsonText: JSON.stringify(cfg, null, 2),
  });
  return inst;
}

// The vnode walker renderToString does, stopping to collect element vnodes instead of stringifying
// them — the only way to reach a handler, which renderToString drops by design.
function walk(vnode, out = []) {
  if (vnode == null || typeof vnode !== "object") return out;
  if (Array.isArray(vnode)) {
    for (const child of vnode) walk(child, out);
    return out;
  }
  const { type, props = {} } = vnode;
  if (type == null) return out;
  if (typeof type === "function") {
    if (type.prototype && typeof type.prototype.render === "function") {
      const inst = new type(props);
      inst.props = props;
      if (inst.state == null) inst.state = {};
      return walk(inst.render(inst.props, inst.state, inst.context), out);
    }
    return walk(type(props), out);
  }
  out.push(vnode);
  return walk(props.children, out);
}

// Binding the lookup to the visible label rather than document order keeps these assertions on
// the question the operator reads after a reorder.
const controlFor = (kind) => (tree, label) => {
  for (const node of walk(tree)) {
    if (node.type !== "label" || !renderToString(node).includes(label)) continue;
    const found = walk(node).find((n) => n.type === kind);
    if (found) return found;
  }
  return null;
};
const inputFor = controlFor("input");
const radiosFor = (tree, label) => {
  const group = walk(tree).find(
    (node) => node.type === "fieldset" && renderToString(node).includes(label),
  );
  return group ? walk(group).filter((node) => node.type === "input" && node.props.type === "radio") : [];
};
const radioFor = (tree, label, value) =>
  radiosFor(tree, label).find((node) => node.props.value === value);
const selectedRadio = (tree, label) => radiosFor(tree, label).find((node) => node.props.checked);

const TARI_Q = "Merge-mine Tari?";

const setupOn = (tariMode) => {
  const cfg = clone(REF);
  cfg.tari.mode = tariMode;
  const inst = form(cfg);
  return { inst, tree: inst.renderSetup() };
};

test("the wizard asks whether to merge-mine at all, with No as the first answer (#1855)", () => {
  const { tree } = setupOn("off");
  const radios = radiosFor(tree, TARI_Q);
  assert.ok(radios.length, "the form asks the merge-mining question");
  const options = radios.map((n) => n.props.value);
  assert.deepEqual(options, ["off", "local", "remote"]);
  assert.match(renderToString(setupOn("off").tree), /<strong>No<\/strong>.*Mine Monero only/s);
});

test("a machine that declined merge-mining reads back as declined, not as local (#1855)", () => {
  // The defect this replaces: the select was `remoteTari ? "remote" : "local"`, which had no way
  // to say off. A config holding "off" rendered as "Run the bundled node on this machine", so the
  // wizard misreported the machine to its own operator, and one touch of that control wrote a yes.
  assert.equal(selectedRadio(setupOn("off").tree, TARI_Q).props.value, "off");
  assert.equal(selectedRadio(setupOn("local").tree, TARI_Q).props.value, "local");
  assert.equal(selectedRadio(setupOn("remote").tree, TARI_Q).props.value, "remote");
});

test("answering the merge-mining question writes tari.mode and nothing else (#1855)", () => {
  for (const answer of ["off", "local", "remote"]) {
    const { inst, tree } = setupOn("local");
    radioFor(tree, TARI_Q, answer).props.onChange({ target: { value: answer } });
    assert.equal(inst.state.cfg.tari.mode, answer, `answering ${answer}`);
    // The JSON pane underneath is what gets submitted, so a field edit that does not reach it
    // is an answer the machine never sees.
    assert.equal(JSON.parse(inst.state.jsonText).tari.mode, answer, `${answer} reaches the JSON`);
  }
});

test("an invalid Monero address is red from the first render and after an edit", () => {
  const cfg = clone(REF);
  cfg.monero.wallet_address = "not-an-address";
  const inst = form(cfg);
  let out = renderToString(inst.renderSetup());
  assert.match(out, /<p class="c-bad">A primary Monero address starts with 4\.<\/p>/);
  inputFor(inst.renderSetup(), "Monero payout address").props.onInput({
    target: { value: "still-not-an-address" },
  });
  out = renderToString(inst.renderSetup());
  assert.match(out, /<p class="c-bad">A primary Monero address starts with 4\.<\/p>/);
});

test("every two-to-four-answer setup question renders as full-text radios", () => {
  const tree = setupOn("local").tree;
  const groups = walk(tree).filter((node) => node.type === "fieldset");
  assert.equal(groups.length, 9);
  assert.equal(
    groups.filter((group) => renderToString(group).includes("Enable stratum password?")).length,
    1,
  );
  for (const group of groups) {
    const radios = walk(group).filter(
      (node) => node.type === "input" && node.props.type === "radio",
    );
    assert.ok(radios.length >= 2 && radios.length <= 4, renderToString(group));
    assert.equal(radios.filter((radio) => radio.props.checked).length, 1);
    assert.equal(walk(group).filter((node) => node.type === "select").length, 0);
    assert.equal(walk(group).filter((node) => node.type === "label").length, radios.length);
  }
});

test("declining Tari asks for no Tari payout address, and no node (#1855)", () => {
  const out = renderToString(setupOn("off").tree);
  assert.doesNotMatch(out, /Tari payout address/);
  assert.doesNotMatch(out, /gRPC port/);
  // The Monero half of the form is untouched by the decline — the machine still mines Monero.
  assert.match(out, /Monero payout address/);
  assert.match(out, /Where does Monero data come from\?/);
});

test("the retired prose does not survive the decline it contradicts (#1855)", () => {
  // "this stack always does both, so it needs both addresses" was true until this issue and is
  // now false at every setting, so it must be gone from the form rather than merely hidden when
  // Tari is off. Prose that explains a behaviour is where the stale claim lives, and it never
  // goes red on its own.
  for (const mode of ["off", "local", "remote"]) {
    const out = renderToString(setupOn(mode).tree);
    assert.doesNotMatch(out, /always does both/, mode);
    assert.doesNotMatch(out, /Where does Tari data come from\?/, mode);
  }
});

test("saying yes asks for the payout address, and only a remote node asks where it is (#1855)", () => {
  const yes = setupOn("local");
  const local = renderToString(yes.tree);
  assert.match(local, /Tari payout address/);
  assert.doesNotMatch(local, /gRPC port/);
  assert.doesNotMatch(local, /Node host/);
  // Named at its own input, not swept for in the page text: /required/ would also match the
  // Monero address's, so the loose form is a check that cannot fail while that field exists.
  assert.equal(inputFor(yes.tree, "Tari payout address").props.required, true);
  assert.equal(inputFor(yes.tree, "Monero payout address").props.required, true);

  const remote = renderToString(setupOn("remote").tree);
  assert.match(remote, /Tari payout address/);
  assert.match(remote, /Node host/);
  assert.match(remote, /gRPC port/);
  assert.match(remote, /not encrypted/);
});

test("the disk cost of saying yes is stated before the answer, not after it (#1855)", () => {
  // The operator's complaint was meeting Tari on a machine that never asked for it. A decline
  // that is cheap to make has to state what it costs to accept, so the figure sits on the
  // question itself and shows at every answer, off included.
  for (const mode of ["off", "local", "remote"]) {
    assert.match(renderToString(setupOn(mode).tree), /200 GiB disk budget/, mode);
  }
});

test("the advanced chain-size choice states the current Monero disk budget (#1502)", () => {
  assert.match(renderToString(setupOn("off").tree), /<strong>Pruned<\/strong>.*320 GiB budget/s);
});

test("the chain-size advice stops citing a Tari node on a machine that has none (#1855)", () => {
  // Advanced's "local Monero plus a remote Tari node is the combination that fits" is disk
  // arithmetic for a machine that runs Tari. With Tari off it is advice about software this
  // machine will not install. It is right for BOTH yes answers — that is what makes the gate a
  // gate on the decline and not on the remote branch.
  assert.doesNotMatch(renderToString(setupOn("off").tree), /combination that fits/);
  for (const mode of ["local", "remote"]) {
    const out = renderToString(setupOn(mode).tree);
    assert.match(out, /At 370 GB/, mode);
    assert.match(out, /both local need a 600 GB disk/, mode);
  }
});

test("new setup offers no XvB question", () => {
  assert.doesNotMatch(renderToString(setupOn("off").tree), /Join the XMRvsBeast raffle/);
});

test("the Tari note tells the operator where the switch is, and what a later yes still costs", () => {
  // This note has now been wrong in BOTH directions, so it is pinned to what is true rather than
  // to a phrase. It first promised a Configuration-view switch that did not exist; #1929 put
  // TARI_MODE on CONTROL_DASHBOARD_CONFIRM_KEYS, at which point the correction ("the Configuration
  // view does not carry this switch") became the false half. The operator-visible facts:
  //   - the switch IS there, behind a typed APPLY (confirm tier, no Telegram needed),
  //   - turning it off KEEPS the chain data, so back on resumes instead of re-syncing, and
  //   - answering No stores no tari.wallet_address, which is APPROVAL tier — so a later yes on
  //     this machine needs the approval step, and the note must not imply otherwise.
  // The third is the one a happy-path rewrite drops, so it is asserted separately.
  //
  // Scoped to TariSection ON PURPOSE. The XvbField sibling says "editable from the dashboard" and
  // that is TRUE (XVB_ENABLED -> xvb.enabled), so a needle swept over the whole form would match
  // the honest row and this guard would be pinning the wrong subject.
  const v = (name) => ({ tariWallet: "", tariRemoteHost: "", xvb: true })[name];
  const on = () => () => {};
  // Source wrapping puts newlines inside the sentences, so match on collapsed whitespace.
  const out = renderToString(html`<${TariSection} answer="off" v=${v} on=${on} />`).replace(
    /\s+/g,
    " ",
  );
  assert.doesNotMatch(out, /Configuration view does not carry this switch/);
  assert.doesNotMatch(out, /setting this machine up again from the boot menu/);
  assert.match(out, /Configuration view carries this switch/);
  assert.match(out, /keeps the chain data/i);
  assert.match(out, /adding one later needs the approval step/i);
});

test("TariSection renders from props alone, with no app around it", () => {
  // The form tests above are the ones that matter; this is the narrow guard that neither export
  // reaches back into WizardApp, so a second view can render either one from props alone.
  const v = (name) => ({ tariWallet: "", tariRemoteHost: "", xvb: true })[name];
  const on = () => () => {};
  assert.match(
    renderToString(html`<${TariSection} answer="off" v=${v} on=${on} />`),
    /Merge-mine Tari\?/,
  );
});


test("selecting the target disk defaults Tari off, except where the chains are kept (#3333)", () => {
  const { inst } = setupOn("local");
  inst.state.newMachine = true;
  inst.state.diskBudget = { available_bytes: 1000, local_need_bytes: 528, remote_need_bytes: 208 };
  inst.state.disks = [
    { name: "roomy", state: "empty", data_bytes: 600 },
    { name: "kept", state: "pithead-with-data", data_bytes: 600 },
  ];
  inst.pickDisk({ target: { value: "roomy" } });
  assert.equal(inst.state.cfg.tari.mode, "off");
  inst.pickDisk({ target: { value: "kept" } });
  assert.equal(inst.state.cfg.tari.mode, "off");
  inst.changeWipe({ target: { value: "data" } });
  assert.equal(JSON.parse(inst.state.jsonText).tari.mode, "local");
  inst.edit("tari.mode")({ target: { value: "remote" } });
  inst.pickDisk({ target: { value: "roomy" } });
  assert.equal(inst.state.cfg.tari.mode, "remote");
  assert.equal(tariDiskDefault({ tari_chain_held: true }, [], ""), "local");
  assert.equal(tariDiskDefault({ tari_chain_held: false }, [], ""), "off");
  assert.equal(tariDiskDefault({}, inst.state.disks, "kept", "all"), "off");
});

test("fast sync updates both local chains, warns, and clears remote or disabled chains", () => {
  const { inst } = setupOn("local");
  inst.edit("monero.clearnet_initial_sync")({ target: { value: "true" } });
  assert.equal(inst.state.cfg.tari.clearnet_initial_sync, true);
  assert.match(renderToString(inst.renderSetup()), /exposes your IP address to the Monero network and the Tari network until the initial sync finishes/);
  inst.edit("tari.mode")({ target: { value: "remote" } });
  assert.equal(inst.state.cfg.tari.clearnet_initial_sync, false);
  inst.edit("tari.mode")({ target: { value: "off" } });
  assert.doesNotMatch(renderToString(inst.renderSetup()), /the Tari network/);
  inst.edit("monero.mode")({ target: { value: "remote" } });
  assert.equal(inst.state.cfg.monero.clearnet_initial_sync, false);
  inst.edit("tari.mode")({ target: { value: "local" } });
  assert.equal(inst.state.cfg.tari.clearnet_initial_sync, true);
  inst.edit("monero.clearnet_initial_sync")({ target: { value: "false" } });
  assert.equal(inst.state.cfg.tari.clearnet_initial_sync, false);
  assert.doesNotMatch(renderToString(inst.renderSetup()), /exposes your IP address/);
});


test("sparse JSON preserves reference-local modes when fast sync is edited", () => {
  const { inst } = setupOn("local");
  inst.editJson({ target: { value: '{"monero":{"wallet_address":""}}' } });
  inst.edit("monero.clearnet_initial_sync")({ target: { value: "true" } });
  assert.equal(inst.state.cfg.monero.clearnet_initial_sync, true);
  assert.equal(inst.state.cfg.tari.clearnet_initial_sync, true);
  inst.edit("monero.mode")({ target: { value: "remote" } });
  assert.equal(inst.state.cfg.monero.clearnet_initial_sync, false);
});

test("keeping chains keeps Tari on and wiping everything starts from off (#3333)", () => {
  const { inst } = setupOn("local");
  Object.assign(inst.state, { newMachine: true, diskBudget: { local_need_bytes: 528 }, disks: [{ name: "old", state: "pithead-with-data", data_bytes: 900, data_available_bytes: 100 }] });
  inst.pickDisk({ target: { value: "old" } });
  assert.equal(inst.state.cfg.tari.mode, "off");
  inst.changeWipe({ target: { value: "data" } });
  assert.equal(inst.state.cfg.tari.mode, "local");
  inst.changeWipe({ target: { value: "all" } });
  assert.equal(JSON.parse(inst.state.jsonText).tari.mode, "off");
});
