import { test } from 'node:test';
import assert from 'node:assert/strict';

import { withAlpha, padYAxis, eventColors, donationSeries, workerMarkerStyle, workerPointLabel, WorkerChartCard } from '../../../mining_dashboard/web/static/app/chart.mjs';
import { render } from '../helpers/render.mjs';

test('withAlpha: appends an 8-bit alpha to a #rrggbb hex', () => {
    assert.equal(withAlpha('#58a6ff', '26'), '#58a6ff26');
    assert.equal(withAlpha('#000000', '0d'), '#0000000d');
});

test('withAlpha: non-#rrggbb values pass through opaque (a palette change cannot break fills)', () => {
    // CSS vars can resolve to rgb()/named/already-aa'd colours; those must pass through unchanged.
    for (const v of ['rgb(1,2,3)', 'red', '#abc', '#58a6ff26', '']) {
        assert.equal(withAlpha(v, '26'), v, v);
    }
});

test('padYAxis: pads the range and clamps the floor to zero', () => {
    const s = { min: 100, max: 200 };
    padYAxis(s);
    // pad = max(span*0.2, max*0.03) = max(20, 6) = 20
    assert.equal(s.min, 80);
    assert.equal(s.max, 220);
});

test('padYAxis: the floor is clamped to zero, never negative', () => {
    const s = { min: 10, max: 100 };
    padYAxis(s);
    // pad = max(span*0.2, max*0.03) = max(18, 3) = 18; 10 - 18 < 0 → clamps to 0.
    assert.equal(s.min, 0);
    assert.equal(s.max, 118);
});

test('padYAxis: the magnitude floor applies when the span is flat', () => {
    const s = { min: 1000, max: 1000 };
    padYAxis(s);
    // span is 0, so pad falls back to max*0.03 = 30
    assert.equal(s.min, 970);
    assert.equal(s.max, 1030);
});

test('padYAxis: no-op when the range is non-finite (all series hidden / no data)', () => {
    const s = { min: NaN, max: NaN };
    padYAxis(s);
    assert.ok(Number.isNaN(s.min) && Number.isNaN(s.max));
});

test('eventColors: maps recovery to ok, everything else to loss (#99)', () => {
    const c = { evtOk: '#3fb950', evtLoss: '#d29922' };
    const events = [
        { kind: 'hashrate_loss' },
        { kind: 'hashrate_recovered' },
        { kind: '' },
    ];
    assert.deepEqual(eventColors(events, c), [c.evtLoss, c.evtOk, c.evtLoss]);
});

test('eventColors: tolerates a missing events list', () => {
    assert.deepEqual(eventColors(undefined, { evtOk: 'g', evtLoss: 'r' }), []);
});

test('donationSeries: maps xvb_history donation_fraction (0..1) to a 0..100 percent line (#381)', () => {
    const hist = [
        { x: 1000, donation_fraction: 0.25 },
        { x: 2000, donation_fraction: 1 },
        { x: 3000 }, // missing fraction → 0, never NaN
    ];
    assert.deepEqual(donationSeries(hist), [
        { x: 1000, y: 25 },
        { x: 2000, y: 100 },
        { x: 3000, y: 0 },
    ]);
});

test('donationSeries: tolerates a missing history (XvB off / no samples yet)', () => {
    assert.deepEqual(donationSeries(undefined), []);
    assert.deepEqual(donationSeries([]), []);
});

test('workerMarkerStyle: upgrade markers are triangles, config-apply markers are diamonds (#1015)', () => {
    const c = { accent: '#58a6ff', ticks: '#8b949e' };
    const markers = [
        { kind: 'apply', quiet: false },
        { kind: 'upgrade', quiet: false },
    ];
    const style = workerMarkerStyle(markers, c);
    assert.deepEqual(style.pointStyle, ['rectRot', 'triangle']);
});

test('workerMarkerStyle: a quiet outcome (nothing changed) renders muted, not accent', () => {
    const c = { accent: '#58a6ff', ticks: '#8b949e' };
    const markers = [
        { kind: 'apply', quiet: false },
        { kind: 'apply', quiet: true },
    ];
    const style = workerMarkerStyle(markers, c);
    assert.deepEqual(style.color, [c.accent, c.ticks]);
});

test("WorkerChartCard's range row is NOT the phone-select-collapsible variant (#1874)", () => {
    // The phone CSS rule that swaps ChartCard's Range/Avg buttons for a <select> is scoped to
    // .chart-controls-collapsible, not the bare .chart-controls class — that class is shared by
    // this row (and the Security view's log filters), neither of which got a <select> fallback.
    // Scoping the rule to the bare class would strand this row's buttons hidden with nothing to
    // replace them below the phone breakpoint.
    const html = render(WorkerChartCard, {
        chart: { hashrate: [{ x: 0, y: 1 }], markers: [] },
        range: '24h',
        onRange: () => {},
    });
    assert.match(html, /class="chart-controls" role="group" aria-label="Hashrate chart range"/);
    assert.doesNotMatch(html, /chart-controls-collapsible/);
    assert.doesNotMatch(html, /chart-controls-select/);
});

test('workerMarkerStyle: tolerates a missing marker list', () => {
    const c = { accent: '#58a6ff', ticks: '#8b949e' };
    assert.deepEqual(workerMarkerStyle(undefined, c), { pointStyle: [], color: [] });
});

test('workerPointLabel names each sample\'s source and marks proxy samples approximate (#4520)', () => {
    assert.equal(workerPointLabel({ x: 1000, y: 36420, source: 'rig' }), '36.42 kH/s · rig-reported');
    assert.equal(workerPointLabel({ x: 2000, y: 35000, source: 'proxy' }), '35.00 kH/s · proxy (approximate)');
    assert.equal(workerPointLabel({ x: 3000, y: 1200, source: null }), '1.20 kH/s · source not recorded');
    assert.equal(workerPointLabel({ x: 4000, y: null, source: null }), '');
});

test('WorkerChartCard hands Chart.js a gap as a break and labels each tooltip by source (#4520)', () => {
    const saved = { Chart: globalThis.Chart, document: globalThis.document, getComputedStyle: globalThis.getComputedStyle };
    const configs = [];
    globalThis.Chart = class {
        constructor(canvas, config) {
            configs.push(config);
        }
    };
    globalThis.document = { documentElement: {} };
    globalThis.getComputedStyle = () => ({ getPropertyValue: () => '' });
    try {
        const hashrate = [
            { x: 1000, y: 36420, source: 'rig' },
            { x: 2000, y: null, source: null },
            { x: 3000, y: 35000, source: 'proxy' },
            { x: 4000, y: 1200, source: null },
        ];
        const card = new WorkerChartCard({ chart: { hashrate, markers: [] } });
        card.canvasRef.current = {};
        card.create();
        const [line] = configs[0].data.datasets;
        const { label } = configs[0].options.plugins.tooltip.callbacks;
        assert.equal(line.spanGaps, false);
        assert.deepEqual(line.data.map((p) => p.y), [36420, null, 35000, 1200]);
        assert.deepEqual(
            line.data.map((raw, dataIndex) => label({ dataset: line, raw, dataIndex, parsed: { x: raw.x, y: raw.y } })),
            ['36.42 kH/s · rig-reported', '', '35.00 kH/s · proxy (approximate)', '1.20 kH/s · source not recorded'],
        );
    } finally {
        for (const [key, value] of Object.entries(saved)) {
            if (value === undefined) delete globalThis[key];
            else globalThis[key] = value;
        }
    }
});
