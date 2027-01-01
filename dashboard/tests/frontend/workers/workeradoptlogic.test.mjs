// Unit tests for the click-to-adopt panel logic (#893):
// mining_dashboard/web/static/workers/workeradoptlogic.mjs — field validation (the UX-layer mirror of
// pithead's host/port/token shape guard) and the workers.list[] append the form submits.
//
// Run with Node's built-in test runner (CI runs exactly this):
//     node --test dashboard/tests/frontend/
//
// Mutation-kill notes: each "refused" test would pass a value straight through (empty string, no
// error) if its guard were removed or its regex/range check inverted — the paired "accepted" tests
// on well-formed input catch the opposite direction (a guard so tight it refuses everything).
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";

import {
  buildAdoptedConfig,
  buildRemovedConfig,
  DEFAULT_API_PORT,
  DEFAULT_CONTROL_PORT,
  hostIsInternal,
  isValidRigId,
  validateAdoptFields,
} from "../../../mining_dashboard/web/static/workers/workeradoptlogic.mjs";

// --- validateAdoptFields --------------------------------------------------------------------

test("validateAdoptFields: a well-formed host/port/token is accepted", () => {
  const token = "0123456789abcdef0123456789abcdef";
  assert.equal(validateAdoptFields("10.0.0.9", "8081", "8082", token), "");
  assert.equal(validateAdoptFields("rig1.lan", DEFAULT_API_PORT, DEFAULT_CONTROL_PORT, token), "");
});

test("validateAdoptFields: api_port must be an integer in range", () => {
  assert.notEqual(validateAdoptFields("10.0.0.9", "0", "8082", "tok"), "");
  assert.notEqual(validateAdoptFields("10.0.0.9", "nope", "8082", "tok"), "");
});

test("validateAdoptFields: an empty host is refused", () => {
  assert.notEqual(validateAdoptFields("", "8081", "8082", "tok"), "");
  assert.notEqual(validateAdoptFields("   ", "8081", "8082", "tok"), "");
});

test("validateAdoptFields: a host carrying a port is refused (#122 charset guard)", () => {
  assert.notEqual(validateAdoptFields("10.0.0.9:8082", "8081", "8082", "tok"), "");
});

test("validateAdoptFields: a host carrying a path is refused", () => {
  assert.notEqual(validateAdoptFields("10.0.0.9/../etc", "8081", "8082", "tok"), "");
});

test("validateAdoptFields: a host carrying userinfo is refused", () => {
  assert.notEqual(validateAdoptFields("user@10.0.0.9", "8081", "8082", "tok"), "");
});

test("validateAdoptFields: a scheme-prefixed host is refused", () => {
  assert.notEqual(validateAdoptFields("http://10.0.0.9", "8081", "8082", "tok"), "");
});

test("validateAdoptFields: control_port out of range is refused", () => {
  assert.notEqual(validateAdoptFields("10.0.0.9", "8081", "0", "tok"), "");
  assert.notEqual(validateAdoptFields("10.0.0.9", "8081", "65536", "tok"), "");
});

test("validateAdoptFields: a non-numeric control_port is refused", () => {
  assert.notEqual(validateAdoptFields("10.0.0.9", "8081", "abc", "tok"), "");
});

test("validateAdoptFields: a blank token is refused (bearer-mandatory)", () => {
  assert.notEqual(validateAdoptFields("10.0.0.9", "8081", "8082", ""), "");
  assert.notEqual(validateAdoptFields("10.0.0.9", "8081", "8082", "   "), "");
});

test("validateAdoptFields: a token with a space is refused", () => {
  assert.notEqual(validateAdoptFields("10.0.0.9", "8081", "8082", "has space"), "");
});

test("validateAdoptFields: a weak token gets actionable generation guidance", () => {
  const error = validateAdoptFields("10.0.0.9", "8081", "8082", "short-token");
  assert.match(error, /cryptographically random/);
  assert.match(error, /openssl rand -hex 16/);
});

// --- hostIsInternal (the #122 SSRF floor on a NEW entry) --------------------------------------

test("hostIsInternal: loopback, localhost, link-local, multicast and reserved are internal", () => {
  for (const h of ["127.0.0.1", "localhost", "LOCALHOST", "sub.localhost", "0.0.0.0", "169.254.169.254", "224.0.0.1", "240.0.0.1"]) {
    assert.equal(hostIsInternal(h), true, h);
  }
});

test("hostIsInternal: ordinary LAN/public addresses and hostnames are not internal", () => {
  for (const h of ["192.168.1.50", "10.0.0.9", "8.8.8.8", "rig1.example.com"]) {
    assert.equal(hostIsInternal(h), false, h);
  }
});

test("hostIsInternal: the stack's own docker-bridge subnet is internal, default and custom", () => {
  assert.equal(hostIsInternal("172.28.0.5"), true); // default subnet, no override passed
  assert.equal(hostIsInternal("172.28.0.5", "172.30.0.0/24"), false); // off the CUSTOM subnet
  assert.equal(hostIsInternal("172.30.0.5", "172.30.0.0/24"), true);
});

test("hostIsInternal: a trailing dot does not clear the localhost class", () => {
  // Round-4 finding: curl resolves "localhost." identically to "localhost" (DNS's FQDN-root
  // marker) — dropping the trailing-dot strip (or reordering it after the alias check) reopens
  // this as an unrecognized, letter-containing "hostname" that clears every check below.
  assert.equal(hostIsInternal("localhost."), true);
  assert.equal(hostIsInternal("LOCALHOST."), true);
});

test("hostIsInternal: the standard /etc/hosts loopback aliases are refused", () => {
  // Round-4 finding: real /etc/hosts entries on this stack's own target OS (Debian ships
  // "::1 ip6-localhost ip6-loopback"; RHEL-family ships "127.0.0.1 localhost localhost.localdomain")
  // — verified via `getent hosts` + live curl to resolve to loopback, same as the bare name.
  for (const h of ["localhost.localdomain", "ip6-localhost", "ip6-loopback", "IP6-LOOPBACK."]) {
    assert.equal(hostIsInternal(h), true, h);
  }
});

test("hostIsInternal: a subdomain of an alias is not itself aliased", () => {
  assert.equal(hostIsInternal("sub.ip6-localhost"), false);
});

test("hostIsInternal: alternate IP encodings are refused, not waved through as hostnames", () => {
  // The actual bypass a security review found: each of these fails the naive 4-octet regex, and
  // the original bug then treated "not a recognized dotted-decimal" as "must be a hostname,
  // therefore safe" — exactly the class this stack's own dial (curl) still resolves to a real,
  // dangerous address (all verified against a real curl build during development).
  for (const h of [
    "2130706433", // bare decimal == 127.0.0.1
    "2852039166", // bare decimal == 169.254.169.254 (cloud metadata)
    "0177.0.0.1", // octal-leading-zero octet == 127.0.0.1
    "0x7f000001", // hex == 127.0.0.1
    "0x7f.0x0.0x0.0x1", // per-octet hex == 127.0.0.1
    "127.1", // short/collapsed form == 127.0.0.1
    "010.0.0.1", // octal-leading-zero first octet == 8.0.0.1; refused outright either way
    "000.1.2.3",
  ]) {
    assert.equal(hostIsInternal(h), true, h);
  }
});

test("hostIsInternal: the 0.0.0.0/8 'this network' block is refused beyond the bare address", () => {
  assert.equal(hostIsInternal("0.1.2.3"), true);
});

test("hostIsInternal: a hex literal is refused even though it contains letters", () => {
  assert.equal(hostIsInternal("0xc0.0xa8.0x01.0x32"), true);
});

test("hostIsInternal: ordinary hostnames with digits still pass", () => {
  for (const h of ["rig-1.lan", "a.b.c.d", "rig01.example.com"]) {
    assert.equal(hostIsInternal(h), false, h);
  }
});

test("hostIsInternal: a hostname that would resolve elsewhere is not caught here by design", () => {
  // This function is best-effort, in-browser UX, not the security boundary — it does no DNS
  // resolution, so a hostname that isn't a known loopback alias passes here even if it would
  // actually resolve to loopback (this host's own machine-name self-entry, or an
  // attacker-controlled DNS name). Pinned as a test so a future change can't silently start
  // claiming a guarantee this file cannot keep. The real enforcement resolves at commit time on
  // the host (pithead's _control_host_is_internal) — see tests/stack/test-control-add-only-ssrf.sh.
  assert.equal(hostIsInternal("a-hostname-that-is-not-a-known-alias"), false);
});

test("hostIsInternal agrees with the shared internal-host vectors", () => {
  const url = new URL("../../fixtures/rule-vectors/internal-host.txt", import.meta.url);
  for (const line of readFileSync(url, "utf8").trim().split("\n")) {
    const [host, subnet, expected] = line.split(" ");
    const got = hostIsInternal(host, subnet === "-" ? undefined : subnet);
    assert.equal(got, expected === "internal", line);
  }
});

// --- buildAdoptedConfig ----------------------------------------------------------------------

test("buildAdoptedConfig: appends the new descriptor to an empty workers.list[]", () => {
  const cfg = buildAdoptedConfig({ p2pool: { pool: "mini" } }, "rig1", "10.0.0.9", "8081", "8082", "tok");
  assert.deepEqual(cfg.workers.list, [
    { name: "rig1", host: "10.0.0.9", port: 8081, control_port: 8082, token: "tok" },
  ]);
  assert.equal(cfg.p2pool.pool, "mini"); // every other key rides through untouched
});

test("buildAdoptedConfig: both ports are coerced to numbers", () => {
  const cfg = buildAdoptedConfig({}, "rig1", "10.0.0.9", "18081", "18082", "tok");
  assert.equal(cfg.workers.list[0].port, 18081);
  assert.equal(cfg.workers.list[0].control_port, 18082);
  assert.equal(typeof cfg.workers.list[0].port, "number");
  assert.equal(typeof cfg.workers.list[0].control_port, "number");
});

test("buildAdoptedConfig: an existing entry reappears byte-for-byte, unchanged", () => {
  // The whole point of the add-only shape: the host's own gate refuses anything that touches an
  // already-live descriptor, so this MUST preserve rig1 exactly while appending rig2.
  const live = {
    workers: { list: [{ name: "rig1", host: "10.0.0.9", control_port: 8082, token: "tok1" }] },
  };
  const cfg = buildAdoptedConfig(live, "rig2", "10.0.0.10", "8081", "8082", "tok2");
  assert.deepEqual(cfg.workers.list[0], live.workers.list[0]);
  assert.equal(cfg.workers.list.length, 2);
  assert.equal(cfg.workers.list[1].name, "rig2");
});

test("buildAdoptedConfig: never mutates the live config object it was handed", () => {
  const live = { workers: { list: [{ name: "rig1", host: "a", token: "t" }] } };
  const before = JSON.stringify(live);
  buildAdoptedConfig(live, "rig2", "10.0.0.10", "8081", "8082", "tok2");
  assert.equal(JSON.stringify(live), before);
});

test("buildAdoptedConfig: drops retired SSH from the dashboard proposal", () => {
  const cfg = buildAdoptedConfig({ ssh: { enabled: true }, workers: { list: [] } }, "rig2", "10.0.0.10", "8081", "8082", "tok2");
  assert.equal(Object.hasOwn(cfg, "ssh"), false);
});

test("buildAdoptedConfig: trims stray whitespace off host and token", () => {
  const cfg = buildAdoptedConfig({}, "rig1", " 10.0.0.9 ", "8081", "8082", " tok \n");
  assert.equal(cfg.workers.list[0].host, "10.0.0.9");
  assert.equal(cfg.workers.list[0].token, "tok");
});

test("validateAdoptFields: a blank token is allowed only when optional", () => {
  assert.equal(validateAdoptFields("10.0.0.9", "8081", "8082", "", "", true), "");
  assert.notEqual(validateAdoptFields("10.0.0.9", "8081", "8082", ""), "");
  assert.notEqual(validateAdoptFields("10.0.0.9", "8081", "8082", "short", "", true), "");
});

test("buildAdoptedConfig: an existing name is replaced in place and keeps its masked token", () => {
  const live = { workers: { list: [
    { name: "rig1", host: "10.0.0.9", token: { __secret__: true } },
    { name: "rig2", host: "10.0.0.10", token: { __secret__: true } },
  ] } };
  const cfg = buildAdoptedConfig(live, "rig1", "10.0.0.77", "8081", "8082", "");
  assert.deepEqual(cfg.workers.list[0], {
    name: "rig1", host: "10.0.0.77", port: 8081, control_port: 8082, token: { __secret__: true },
  });
  assert.deepEqual(cfg.workers.list[1], live.workers.list[1]);
});

test("buildRemovedConfig: drops only the named descriptor", () => {
  const live = { p2pool: { pool: "mini" }, workers: { list: [{ name: "rig1" }, { name: "rig2" }] } };
  const cfg = buildRemovedConfig(live, "rig1");
  assert.deepEqual(cfg.workers.list, [{ name: "rig2" }]);
  assert.equal(cfg.p2pool.pool, "mini");
  assert.equal(live.workers.list.length, 2);
});

test("validateAdoptFields: rig_id is optional but must be 32-char lowercase hex when given", () => {
  const tok = "0123456789abcdef0123456789abcdef";
  assert.equal(validateAdoptFields("10.0.0.9", "8081", "8082", tok, ""), "");
  assert.equal(validateAdoptFields("10.0.0.9", "8081", "8082", tok, undefined), "");
  assert.equal(
    validateAdoptFields("10.0.0.9", "8081", "8082", tok, "0a1b2c3d4e5f60718293a4b5c6d7e8f9"),
    "",
  );
  assert.match(validateAdoptFields("10.0.0.9", "8081", "8082", tok, "0A1B2C3D4E5F60718293A4B5C6D7E8F9"), /rig_id/);
  assert.match(validateAdoptFields("10.0.0.9", "8081", "8082", tok, "not-hex"), /rig_id/);
  assert.match(validateAdoptFields("10.0.0.9", "8081", "8082", tok, "0a1b2c3d4e5f60718293a4b5c6d7e8f"), /rig_id/);
});

test("isValidRigId: only 32-character lowercase hex ids qualify for prefill", () => {
  assert.equal(isValidRigId("0a1b2c3d4e5f60718293a4b5c6d7e8f9"), true);
  assert.equal(isValidRigId("shed-1"), false);
  assert.equal(isValidRigId(""), false);
  assert.equal(isValidRigId(undefined), false);
  assert.equal(isValidRigId("0A1B2C3D4E5F60718293A4B5C6D7E8F9"), false);
});

test("buildAdoptedConfig: a valid rig_id rides on the new entry, trimmed and lowercased", () => {
  const cfg = buildAdoptedConfig({}, "rig1", "10.0.0.9", "8081", "8082", "tok", " 0A1B2C3D4E5F60718293A4B5C6D7E8F9 ");
  assert.equal(cfg.workers.list[0].rig_id, "0a1b2c3d4e5f60718293a4b5c6d7e8f9");
});

test("buildAdoptedConfig: an absent or malformed rig_id never lands in the config", () => {
  const absent = buildAdoptedConfig({}, "rig1", "10.0.0.9", "8081", "8082", "tok").workers.list[0];
  assert.equal(Object.hasOwn(absent, "rig_id"), false);
  const malformed = buildAdoptedConfig({}, "rig1", "10.0.0.9", "8081", "8082", "tok", "not-hex").workers
    .list[0];
  assert.equal(Object.hasOwn(malformed, "rig_id"), false);
});
