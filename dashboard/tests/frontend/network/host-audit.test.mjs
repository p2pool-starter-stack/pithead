import { test } from 'node:test';
import assert from 'node:assert/strict';
import { clone, renderApp } from '../harness.mjs';
import { POS } from '../../../mining_dashboard/web/static/network/topology.mjs';

const audit = (over) => ({
    loaded: true, would_drop: 0, counters: [], host_violations: 0, unmonitored: false, ...over,
});
const view = (egress_audit) => {
    const s = clone();
    s.egress_audit = egress_audit;
    return renderApp({ state: s });
};

test('counted packets: a neutral line that names the count and says expected traffic is included', () => {
    const out = view(audit({ would_drop: 3, host_violations: 3 }));
    assert.match(out, /<div class="host-audit" id="host-audit-loaded">/);
    assert.match(out, /3 new outbound packets counted since it loaded/);
    assert.match(out, /Expected traffic is included/);
    assert.match(out, /router's connection log/);
    assert.match(out, /host traffic audited/);
    assert.doesNotMatch(out, /c-bad|allowlist|violations|host-audit-unmonitored/i);
});

test('the panel counts would_drop, expected traffic included, not the narrower host_violations', () => {
    assert.match(view(audit({ would_drop: 9, host_violations: 2 })), /9 new outbound packets counted/);
});

test('a single counted packet is singular', () => {
    assert.match(view(audit({ would_drop: 1, host_violations: 1 })), /1 new outbound packet counted/);
});

test('audit loaded with nothing counted: the same neutral line', () => {
    const out = view(audit());
    assert.match(out, /id="host-audit-loaded"/);
    assert.match(out, /no new outbound packets counted since it loaded/);
    assert.doesNotMatch(out, /c-bad|allowlist|violations|host-audit-unmonitored/i);
});

test('audit table not loaded: the unmonitored indicator shows and the scope says not observed', () => {
    const out = view(audit({ loaded: false, unmonitored: true }));
    assert.match(out, /id="host-audit-unmonitored"/);
    assert.match(out, /host traffic not observed/);
    assert.doesNotMatch(out, /host-audit-loaded/);
});

test('host nodes render with the distinct host style and carry positions', () => {
    const out = view(audit());
    assert.equal((out.match(/topo-node topo-sys/g) || []).length, 3);
    const s = clone();
    const hostNodes = s.topology.nodes.filter((n) => n.scope === 'host');
    assert.deepEqual(hostNodes.map((n) => n.id).sort(), ['host-containers', 'host-time-sync', 'host-updates']);
    for (const n of hostNodes) {
        assert.equal(n.zone, 'host');
        assert.ok(POS[n.id], `${n.id} needs a POS entry`);
    }
});

test('every fixture topology edge endpoint can be placed', () => {
    const s = clone();
    const ids = new Set(Object.keys(POS));
    for (const e of s.topology.edges) {
        assert.ok(ids.has(e.from) && ids.has(e.to), `${e.from}->${e.to}`);
    }
});
