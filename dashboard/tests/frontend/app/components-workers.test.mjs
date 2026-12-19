import { test } from 'node:test';
import assert from 'node:assert/strict';
import { WORKER_COLUMNS } from '../../../mining_dashboard/web/static/app/logic.mjs';
import { clone, renderApp, UI } from '../harness.mjs';

// --- Workers table ----------------------------------------------------------------------

test('WorkersTable renders headers and a row per worker with status classes', () => {
    const html = renderApp();
    for (const label of ['Worker', 'IP', 'Uptime', 'Accepted', 'Rejected']) {
        assert.match(html, new RegExp(`>${label}<`), `missing column: ${label}`);
    }
    assert.match(html, /rig-alpha/);
    assert.match(html, /rig-bravo/);
    assert.match(html, /status-ok/); // the online worker's row
    assert.match(html, /status-bad/); // the offline worker's row
    assert.match(html, /badge-ok">P2Pool/); // PoolBadge for a p2pool worker
});

test('WorkersTable has a visually-hidden caption and scope="col" on every header (#1859)', () => {
    const html = renderApp();
    assert.match(html, /<table id="workers-table">\s*<caption class="sr-only">Workers<\/caption>/);
    const headerRow = html.match(/<table id="workers-table">[\s\S]*?<\/thead>/)[0];
    const ths = headerRow.match(/<th\b[^>]*>/g);
    assert.equal(ths.length, WORKER_COLUMNS.length);
    for (const th of ths) assert.match(th, /scope="col"/, `missing scope="col": ${th}`);
});

test('WorkersTable marks the sorted column, visibly and via aria-sort (#656)', () => {
    // No sort chosen (server order): no column claims a direction.
    assert.doesNotMatch(renderApp(), /aria-sort/);
    const asc = renderApp({ ui: { ...UI, sortIndex: 0, sortAsc: true } });
    assert.match(asc, /<th[^>]*class="sorted"[^>]*aria-sort="ascending"[^>]*><button[^>]*>Worker<span class="sort-arrow"> ▲<\/span>/);
    const desc = renderApp({ ui: { ...UI, sortIndex: 0, sortAsc: false } });
    assert.match(desc, /aria-sort="descending"[^>]*><button[^>]*>Worker<span class="sort-arrow"> ▼<\/span>/);
});

test('WorkersTable sort headers are real buttons, so keyboard can sort (#671)', () => {
    // A native <button> is focusable and activates on Enter/Space, firing the same onClick
    // (onSort) path the mouse takes — keyboard operability rides on the element choice, so
    // the component-tier assertion is that every header's click target IS a native button.
    const html = renderApp();
    const btns = html.match(/<button type="button" class="th-sort-btn" title="Sort by /g) || [];
    assert.equal(btns.length, WORKER_COLUMNS.length);
    assert.match(html, /<th scope="col"><button type="button" class="th-sort-btn" title="Sort by Worker">Worker</);
});

test('WorkersTable with no workers shows the connect hint instead of a bare table (#385)', () => {
    // A known host must never fall back to the docs placeholder (#1873).
    const s = clone();
    s.workers = [];
    const html = renderApp({ state: s });
    assert.match(html, /Workers Alive/);
    assert.match(html, /No workers connected yet/);
    assert.match(html, new RegExp(`${s.stratum_host}:3333`));
    assert.doesNotMatch(html, /YOUR_STACK_IP/);
    assert.match(html, /docs\/workers\.md/); // links the workers guide
    assert.doesNotMatch(html, /workers-table/); // no empty table skeleton
    assert.doesNotMatch(html, /rig-alpha/);
});

test('WorkersTable connect hint falls back to the docs placeholder only when host_addr is also unset (#1873)', () => {
    const s = clone();
    s.workers = [];
    s.stratum_host = 'Unknown Host';
    const html = renderApp({ state: s });
    assert.match(html, /YOUR_STACK_IP:3333/);
});

test('WorkersTable connect hint follows a loopback stratum bind and says local only (#3384)', () => {
    const s = clone();
    s.workers = [];
    s.host_ip = '192.168.1.10';
    s.stratum_host = '127.0.0.1';
    s.stratum_local_only = true;
    const html = renderApp({ state: s });
    assert.match(html, /<code>127\.0\.0\.1:3333<\/code>/);
    assert.doesNotMatch(html, /<code>192\.168\.1\.10/);
    assert.match(html, /Local connections only/);
});

test('WorkersTable connect hint uses the real host IP when known (#385)', () => {
    const s = clone();
    s.workers = [];
    s.stratum_host = '192.168.1.10';
    const html = renderApp({ state: s });
    assert.match(html, /192\.168\.1\.10:3333/);
    assert.doesNotMatch(html, /Unknown Host:3333/);
    // A custom p2pool.stratum_port (#172) flows into the hint — the UI never lies about where
    // rigs must point.
    const custom = clone();
    custom.workers = [];
    custom.stratum_host = '192.168.1.10';
    custom.stratum_port = 4444;
    assert.match(renderApp({ state: custom }), /192\.168\.1\.10:4444/);
    // A populated fleet — even all-offline — keeps the table, never the hint.
    const offline = clone();
    offline.workers = offline.workers.map((w) => ({ ...w, status: 'offline' }));
    assert.doesNotMatch(renderApp({ state: offline }), /No workers connected yet/);
});

test('ProxyTotals footer is hidden until the proxy reports data', () => {
    assert.doesNotMatch(renderApp(), /Proxy totals/); // fixture has has_data:false
    const s = clone();
    s.proxy_summary.has_data = true;
    s.proxy_summary.accepted = '1200';
    assert.match(renderApp({ state: s }), /Proxy totals/);
});

test('ProxyTotals reddens the rejected figure only when reject_level is high', () => {
    // The base fixture's workers are all clean, so nothing reaches the styled-rejects branch.
    const s = clone();
    Object.assign(s.proxy_summary, {
        has_data: true, accepted: '1200', rejected: '50', reject_pct: '4%',
        reject_level: 'high', invalid: '0', best: '123',
    });
    assert.match(renderApp({ state: s }), /status-bad">50/); // high -> rejected total is reddened
    s.proxy_summary.reject_level = 'ok';
    assert.doesNotMatch(renderApp({ state: s }), /status-bad">50/); // ok -> plain, not reddened
});

test('WorkersTable surfaces the per-rig api-unreadable and reject badges, and the pool badge variants', () => {
    // The single fixture pins both workers to pool=p2pool, api_ok=null, reject_flag=null, so these
    // three problem-rig signals — the whole point of the pool/api/rejected columns — never render.
    const s = clone();
    Object.assign(s.workers[0], { api_ok: false, adopted: true }); // adopted rig, dead feed
    s.workers[0].reject_flag = { text: '90% rejected', title: 'high reject rate' };
    s.workers[0].pool = 'xvb'; // purple XvB badge
    s.workers[1].pool = 'somethingelse'; // unrecognised -> Unknown (bad) badge
    const html = renderApp({ state: s });
    assert.match(html, /api ⚠/); // api_ok===false badge (only UI signal a rig's API is unreadable)
    assert.match(html, /90% rejected/); // per-row reject badge (how you spot a problem rig)
    assert.match(html, /badge-purple">XvB/);
    assert.match(html, /badge-bad">Unknown/);
});

test('WorkersTable renders the RigForge chips (no version badge) when present, nothing when absent (#235)', () => {
    // A plain-xmrig worker has no `rigforge` (the server sends null) -> no chips, no error.
    const plain = clone();
    plain.workers.forEach((w) => (w.rigforge = null));
    const plainHtml = renderApp({ state: plain });
    assert.doesNotMatch(plainHtml, /rf 1\.7\.0/);
    assert.doesNotMatch(plainHtml, /throttling/);

    // A RigForge worker carries the server-built {version, chips} view.
    const rf = clone();
    rf.workers[0].rigforge = {
        version: '1.7.0',
        miner_down: false,
        chips: [
            { text: 'throttling', variant: 'bad', title: 'hot' },
            { text: 'gov: performance', variant: 'ok', title: '' },
            { text: '142 W · 86.9 H/s·W', variant: 'outline', title: 'power' },
        ],
    };
    rf.workers[1].rigforge = null; // the other rig is plain xmrig
    const html = renderApp({ state: rf });
    assert.doesNotMatch(html, /rf 1\.7\.0/); // version is Worker Inspect's InfoCard, not the row (#3031)
    assert.match(html, /badge-bad" title="hot">throttling/); // a bad chip
    assert.match(html, /gov: performance/);
    assert.match(html, /142 W · 86.9 H\/s·W/);
});

test('WorkersTable badges a rig running an older RigForge — and only that rig (#596)', () => {
    const s = clone();
    s.workers[0].rigforge_update = { available: true, latest: 'v1.11.2', url: 'https://h/v1.11.2' };
    s.workers[1].rigforge_update = null; // current / plain-xmrig rig -> no badge
    const html = renderApp({ state: s });
    assert.match(html, /rf v1\.11\.2 available/); // the accent callout renders
    assert.match(html, /A newer RigForge release is available: v1\.11\.2/); // tooltip
    assert.equal(html.match(/rf v1\.11\.2 available/g).length, 1); // exactly one rig badged

    const none = clone();
    none.workers.forEach((w) => (w.rigforge_update = null));
    assert.doesNotMatch(renderApp({ state: none }), /RigForge release is available/);
});

const rowOf = (html, name) => html.match(new RegExp(`<tr class="[^"]*">(?:(?!</tr>)[\\s\\S])*${name}[\\s\\S]*?</tr>`))[0];

test('WorkersTable labels where each rig mines and never shows an elsewhere rig alive (#4072)', () => {
    const s = clone();
    const [a, b] = s.workers;
    Object.assign(a, { name: 'rig-away', mining: { state: 'on_backup', pool: 'backup.example:3333' } });
    Object.assign(b, { name: 'rig-dark', mining: { state: 'not_connected', pool: null } });
    s.workers.push({ ...a, name: 'rig-unk', mining: { state: 'unknown', pool: null } });
    s.workers.push({ ...a, name: 'rig-here', mining: { state: 'mining_here', pool: 'h:3333' } });
    const html = renderApp({ state: s });
    const away = rowOf(html, 'rig-away');
    assert.match(away, /on backup pool: backup\.example:3333/);
    assert.match(away, /DOWN/);
    assert.match(away, /^<tr class="status-bad"/);
    assert.match(rowOf(html, 'rig-dark'), /not connected to this Pithead/);
    assert.match(rowOf(html, 'rig-unk'), /mining location unknown/);
    const here = rowOf(html, 'rig-here');
    assert.doesNotMatch(here, /mining-note/);
    assert.match(here, /^<tr class="status-ok"/);
});

test('WorkersTable explains DOWN beside telemetry and has no telemetry column (#4591)', () => {
    const s = clone();
    Object.assign(s.workers[0], {
        name: 'rig-tele',
        status: 'offline',
        mining: { state: 'mining_here', pool: null },
        telemetry_h60: 31000,
        h60_str: '—',
        h60_title: 'Worker is offline',
        h15_str: '33.00 kH/s',
        h15_title: 'Worker is offline; last proxy 10m reading',
    });
    const row = rowOf(renderApp({ state: s }), 'rig-tele');
    assert.match(row, /<td title="Worker is offline; last proxy 10m reading">33.00 kH\/s<\/td>/);
    assert.match(row, /DOWN/);
    assert.match(row, /telemetry only — not this Pithead/);
    assert.match(row, /<td title="Worker is offline">—<\/td>/);
    assert.doesNotMatch(renderApp({ state: s }), /Rig telemetry/);
});

test('WorkersTable lists an unnamed proxy client with no inspect path, badges included (#4072)', () => {
    const s = clone();
    s.control_enabled = true;
    Object.assign(s.workers[0], {
        name: 'unnamed proxy worker (10.0.0.9)',
        unnamed: true,
        ip: '10.0.0.9',
        api_ok: false,
        adopted: false,
        rigforge_update: { available: true, latest: 'v1.11.2', url: 'https://h/v1.11.2' },
    });
    Object.assign(s.workers[1], { api_ok: false, adopted: false });
    const html = renderApp({ state: s });
    const row = rowOf(html, 'unnamed proxy worker');
    assert.match(row, /10\.0\.0\.9/);
    assert.match(row, /not adopted/);
    assert.doesNotMatch(row, /<button/);
    assert.match(rowOf(html, 'rig-bravo'), /worker-name-link/);
    assert.match(rowOf(html, 'rig-bravo'), /<button[^>]*>not adopted/);
});
