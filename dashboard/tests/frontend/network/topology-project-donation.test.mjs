import { test } from 'node:test';
import assert from 'node:assert/strict';

import { html } from '../../../mining_dashboard/web/static/app/preact.mjs';
import { POS, StackTopology, edgePath } from '../../../mining_dashboard/web/static/network/topology.mjs';
import { renderToString } from '../helpers/render.mjs';

const nodes = ['xmrig-proxy', 'tor', 'internet'].map((id) => ({ id, label: id, zone: 'host' }));
const edge = (to, route, label) => ({ from: 'xmrig-proxy', to, route, label, kind: 'egress' });

function paths(edges) {
    const out = renderToString(html`<${StackTopology} topology=${{ nodes, edges }} />`);
    return [...out.matchAll(/<path d="([^"]+)"[^>]*>\s*<title>([^<]*)<\/title>/g)].map((m) => ({
        d: m[1],
        title: m[2],
    }));
}

for (const [xvbRoute, projectRoute] of [
    ['tor', 'inactive'],
    ['inactive', 'tor'],
    ['tor', 'tor'],
    ['clearnet', 'clearnet'],
]) {
    test(`XvB ${xvbRoute} and project donation ${projectRoute} draw separate, inspectable edges`, () => {
        const to = (r) => (r === 'clearnet' ? 'internet' : 'tor');
        const drawn = paths([
            edge(to(xvbRoute), xvbRoute, 'XvB donation'),
            edge(to(projectRoute), projectRoute, 'Project donation'),
        ]);
        const xvb = drawn.find((p) => p.title.includes('XvB donation'));
        const project = drawn.find((p) => p.title.includes('Project donation'));
        assert.ok(xvb && project);
        assert.notEqual(xvb.d, project.d);
        assert.match(xvb.title, xvbRoute === 'tor' ? /· Tor/ : xvbRoute === 'clearnet' ? /· Clearnet/ : /· Inactive/);
        assert.match(
            project.title,
            projectRoute === 'tor' ? /· Tor/ : projectRoute === 'clearnet' ? /· Clearnet/ : /· Inactive/,
        );
    });
}

test('the project donation lane ends inside the Tor hub and the internet node', () => {
    for (const target of ['tor', 'internet']) {
        const d = edgePath({ from: 'xmrig-proxy', to: target, label: 'Project donation' }, POS['xmrig-proxy'], POS[target]);
        const y = Number(d.match(/V([0-9.]+) H[0-9.]+$/)[1]);
        assert.ok(y > POS[target].y && y < POS[target].y + POS[target].h);
        assert.notEqual(d, edgePath({ from: 'xmrig-proxy', to: target, label: 'XvB donation' }, POS['xmrig-proxy'], POS[target]));
    }
});
