#!/usr/bin/env node
import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { releaseCorePath } from './bench-multi-project-e2e.mjs';
import { addWorkload } from './lib/bench-multi-project-fixtures.mjs';
import { attribute, category, prelaunchWebKit, sampleFootprint, webKitServicePids } from './lib/bench-multi-project-processes.mjs';
import { checkSLOs, compareReports, markdownReport, memoryMetrics, summarize } from './lib/bench-multi-project-report.mjs';

const samples = Array.from({ length: 20 }, (_, i) => i + 1);
const metrics = summarize(samples);
assert.deepEqual(metrics, { count: 20, p50: 10, p95: 19, p99: 20,
  ci95: { p50: [6, 14], p95: [15, 20], p99: [17, 20] } });
assert.deepEqual(summarize(samples), metrics);
for (const invalid of [[], [NaN], [-1], [Infinity]]) assert.throws(() => summarize(invalid));

const dir = mkdtempSync(path.join(os.tmpdir(), 'phase0-unit-'));
try {
  const triple = 'aarch64-apple-darwin';
  for (const targetDir of ['rust/target/macos', 'rust/target']) {
    const target = path.join(dir, targetDir);
    const native = path.join(target, 'release/libmacidea_core.dylib');
    const targeted = path.join(target, triple, 'release/libmacidea_core.dylib');
    for (const library of [native, targeted]) {
      mkdirSync(path.dirname(library), { recursive: true });
      writeFileSync(library, '');
      assert.equal(releaseCorePath(target, triple), library);
    }
  }

  const rows = [
    { pid: 10, executable: 'MacIDEA', category: 'host', rssBytes: 100 },
    { pid: 11, executable: 'git', category: 'git', rssBytes: 50 },
  ];
  for (const [capture, contents] of [
    [{ status: 1 }, undefined], [{ status: 0 }, undefined], [{ status: 0 }, '{'],
    [{ status: 1 }, '{"processes":[]}'], [{ error: Error('capture timed out') }, undefined],
  ]) {
    const file = path.join(dir, 'footprint.json');
    rmSync(file, { force: true });
    const sample = sampleFootprint(rows, file, 0, () => {
      if (contents !== undefined) writeFileSync(file, contents);
      return capture;
    });
    assert.equal(sample.complete, false);
    assert.equal(sample.totalFootprintBytes, null);
    assert.equal(sample.totalRSSBytes, 150);
    assert.deepEqual(sample.processes, rows.map(row => ({ ...row, footprintBytes: null })));
    assert.ok(sample.errors.length);
  }

  const fixture = addWorkload(dir, 1);
  assert.equal(fixture.tabs.length, 8);
  assert.equal(new Set(fixture.tabs).size, 8);
  for (const file of fixture.regular) assert.equal(statSync(file).size, 100 * 1024);
  assert.equal(statSync(fixture.fastNative).size, 12 << 20);
  assert.equal(statSync(fixture.virtualized).size, 25 << 20);
  const lines = readFileSync(fixture.minifiedMarkdown, 'utf8').split('\n');
  assert.equal(lines.length, 4);
  assert.equal(lines[0], '\x60\x60\x60javascript');
  assert.equal(Buffer.byteLength(lines[1]), 57 * 1024);
  assert.match(lines[1], /a&b<c>d/);
  assert.equal(lines[2], '\x60\x60\x60');
  assert.throws(() => addWorkload(dir, 1), { code: 'EEXIST' });
} finally { rmSync(dir, { recursive: true, force: true }); }

const row = (pid, ppid, executable, pgid = pid) => ({ pid, ppid, pgid, start: 'T0', executable });
const old = row(40, 1, 'com.apple.WebKit.WebContent');
const table = [row(10, 1, 'MacIDEA'), row(11, 10, '/bin/git'), row(12, 11, 'macidea-http-sidecar'),
  row(13, 1, '/bin/gopls', 10), row(20, 1, 'com.apple.WebKit.WebContent'),
  row(21, 1, 'com.apple.WebKit.GPU'), row(22, 1, 'com.apple.WebKit.Networking'),
  row(23, 1, 'com.apple.WebKit.WebContent'), row(24, 1, 'git'), old];
const before = prelaunchWebKit([old]);
const owned = attribute(table, 10, before, { 20: 10, 21: 10, 22: 10, 23: 999, 40: 10 });
assert.deepEqual(owned.map(p => p.category), ['host', 'git', 'sidecar', 'LSP', 'WebContent', 'WebKit.GPU', 'WebKit.Networking']);
const services = webKitServicePids('services = {\n  20 - com.apple.WebKit.WebContent.abc\n  0 - com.apple.WebKit.GPU\n}\n  23 - com.apple.WebKit.WebContent.foreign');
assert.deepEqual([...services], [20]);
assert.deepEqual(attribute(table, 10, before, { 20: 999 }, new Map(), services).filter(p => p.category === 'WebContent').map(p => p.pid), [20]);
assert.equal(category('/tmp/a git repository/unrelated'), 'other');
assert.equal(category('/opt/node', 'node /opt/node_modules/typescript-language-server/lib/cli.mjs --stdio'), 'LSP');
assert.equal(category('/opt/python3.12', 'python3 -m basedpyright.langserver'), 'LSP');
assert.equal(category('/opt/node', 'node /tmp/project/src/main.js'), 'other');
assert.equal(attribute([row(30, 1, '/bin/git')], 10, before, {}, new Map([['30/T0', 'host descendant']])).length, 1);
assert.equal(attribute([row(30, 1, '/bin/git')], 10, before, {}, new Map([['30/T1', 'host descendant']])).length, 0);

const stage = n => ({ complete: true, totalFootprintBytes: n * 2 ** 20, totalRSSBytes: n * 2 ** 20,
  processes: [], categories: { WebContent: { count: 1, footprintBytes: n * 1024, rssBytes: n * 2048 } } });
const stages = { stage0_one: stage(100), stage0_two: stage(110), stage0_three: stage(120), stage0_four: stage(130),
  stage1_one_preview: stage(140), stage1_steady: stage(150), stage2_after_close: stage(110), stage3_precision_idle: stage(150) };
const digest = 'b'.repeat(64);
const core = { sha256: digest, provenance: { revision: 'abc', configuration: 'release', dirty: false, sha256: digest } };
stages.stage1_mixed_tools = { ...stage(250), categories: { git: { count: 1 }, LSP: { count: 1 } },
  processes: [{ executable: '/tools/macidea-db-sidecar' }] };
const current = { benchmark: 'multi-project', schemaVersion: 1, head: 'abc', mode: 'verify', scope: 'full', core,
  mixedTools: { terminal: true, gitHistory: true, sqlite: true, goplsReady: true },
  identity: { version: '1', dirty: false, revision: 'abc' }, releaseBuild: true, maxMainThreadBlockMs: 15,
  config: { workload: ['a'], warmup: 5, iterations: 50, platform: 'Darwin', cpu: 'arm64', ramBytes: 100 },
  metrics: {}, stages, snapshots: [], memory: memoryMetrics(stages), precisionIdleVerified: true,
  policy: { warmEditorBytes: 0, warmEditorViews: 0, indexCacheBytes: 0, evictedStrongReferences: 0 } };
for (const name of ['warm_tab_switch', 'cold_open_regular', 'cold_open_fast_native', 'cold_open_virtualized',
  'markdown_preview_mode_switch', 'markdown_width_mode_switch', 'multi_project_switch', 'markdown_minified_render',
  'h1_markdown_split_rebuild_ms']) current.metrics[name] = { ...metrics, p50: 1, p99: 2, count: 50 };
current.metrics.cold_open_fast_native.fastNativeUndoVerified = true;
current.metrics.cold_open_virtualized.virtualizedFirstPageLines = 60;
Object.assign(current.metrics.markdown_width_mode_switch, { mermaidRenderCountDelta: 0, domPatchCountDelta: 0 });
Object.assign(current.metrics.markdown_minified_render, { htmlInflationRatio: 3, verbatim: true });
const baseline = { ...current, mode: 'baseline', memory: { ...current.memory, steadyMiB: 500 } };
const coreOnly = { ...current, scope: 'core-only', stages: {}, memory: {}, identity: {},
  metrics: { markdown_minified_render: current.metrics.markdown_minified_render } };
assert.deepEqual(checkSLOs(coreOnly).filter(g => !g.pass), []);
assert.deepEqual(compareReports(coreOnly, baseline).incompatible, ['incompatible benchmark scope']);
for (const change of [{ configuration: 'debug' }, { revision: 'stale' }, { sha256: 'a'.repeat(64) }, { dirty: true }]) {
  const differentCore = { ...core, provenance: { ...core.provenance, ...change } };
  assert.ok(checkSLOs({ ...coreOnly, core: differentCore }).some(g => !g.pass));
  assert.equal(checkSLOs(current, { ...baseline, core: differentCore }).find(g => g.name.startsWith('reduction')).pass, false);
}
assert.equal(checkSLOs({ ...coreOnly, core: {} }).find(g => g.name === 'matching Release core').pass, false);
assert.deepEqual(current.memory.marginalProjectMiB, [10, 10, 10, 10]);
assert.equal(current.memory.recoveryPercent, 80);
current.gates = checkSLOs(current, baseline);
assert.deepEqual(current.gates.filter(g => !g.pass), []);
for (const [executable, isDatabase] of [['macidea-db-sidecar', true], ['macidea-http-sidecar', false]]) {
  const processes = [{ executable, category: 'sidecar', projectIndex: 1 }];
  const gates = checkSLOs({ ...current, stages: { ...stages,
    stage1_mixed_tools: { ...stages.stage1_mixed_tools, processes },
    stage3_precision_idle: { ...stages.stage3_precision_idle, processes },
  } }, baseline);
  assert.equal(gates.find(g => g.name.startsWith('mixed terminal')).pass, isDatabase);
  assert.equal(gates.find(g => g.name.startsWith('precision idle')).pass, !isDatabase);
}
const phase0 = { ...current, precisionIdleVerified: false, stages: { ...stages }, policy: undefined };
delete phase0.stages.stage3_precision_idle;
assert.equal(checkSLOs(phase0, baseline).some(g => g.name.includes('precision idle')), false);
assert.equal(checkSLOs({ ...phase0, precisionIdleVerified: true }, baseline)
  .find(g => g.name.includes('precision idle')).pass, false);
current.comparison = compareReports(current, baseline);
assert.equal(current.comparison.changes['memory.steadyMiB'].percent, -70);
assert.deepEqual(current.comparison.incompatible, []);
const markdown = markdownReport(current);
assert.match(markdown, /Build 1 at \x60abc\x60/);
assert.match(markdown, /\n\| stage1_steady \| WebContent \|/);
assert.match(markdown, /## Comparison/);
assert.match(markdown, /fast native insert and undo \| true/);
const coreReport = markdownReport({ ...coreOnly, gates: checkSLOs(coreOnly),
  slowReader: { documentBytes: 1048576, callerPendingWhileBodyPaused: true, ffiMilliseconds: 1 } });
assert.match(coreReport, /Slow-reader LSP probe/);
assert.doesNotMatch(coreReport, /Memory stage|Recovery of incremental footprint/);

const missing = memoryMetrics({ ...stages, stage1_steady: { ...stage(1), complete: false } });
assert.equal(missing.steadyMiB, null);
assert.equal(missing.webContentOneToThreeDeltaMiB, null);
const partial = { ...stage(150), complete: false, totalFootprintBytes: null };
assert.match(markdownReport({ ...current, stages: { partial } }), /partial \| Total \| 0 \| unavailable/);
const broken = { ...current, identity: { ...current.identity, dirty: true }, memory: missing, maxMainThreadBlockMs: 16,
  metrics: { ...current.metrics, warm_tab_switch: { count: 49, p50: 3, p99: 9 } } };
const failures = checkSLOs(broken, baseline).filter(g => !g.pass).map(g => g.name);
for (const name of ['clean release HEAD', 'warm_tab_switch.samples', 'warm_tab_switch.p50_ms',
  'warm_tab_switch.p99_ms', 'maxMainThreadBlockMs', 'steady footprint MiB']) assert.ok(failures.includes(name));
const different = { ...baseline, config: { ...baseline.config, cpu: 'other' } };
assert.deepEqual(compareReports(current, different).incompatible, ['incompatible cpu']);
assert.equal(checkSLOs(current, different).find(g => g.name.startsWith('reduction')).pass, false);
console.log('Multi-project benchmark tests passed.');
