import path from 'node:path';

// Nearest-rank statistics keep the observed tail intact, including for N < 100.
export const bootstrap = Object.freeze({ resamples: 2000, seed: 0x4d494445, confidence: 0.95 });
const percentiles = [50, 95, 99];
const rank = (sorted, p) => sorted[Math.ceil(sorted.length * p / 100) - 1];
const numeric = (a, b) => a - b;
const isDatabaseSidecar = p => path.basename(p.executable ?? '') === 'macidea-db-sidecar';
const mib = 1024 ** 2;

export function summarize(samples) {
  if (!Array.isArray(samples) || !samples.length || samples.some(x => !Number.isFinite(x) || x < 0)) {
    throw new Error("Expected a nonempty series of finite, nonnegative latency samples");
  }
  const sorted = [...samples].sort(numeric);
  let state = bootstrap.seed;
  function draw() {
    // A seeded 32-bit LCG. Use the high bits to select a uniform sample index.
    state = (Math.imul(state, 1664525) + 1013904223) >>> 0;
    return samples[Math.floor(state / 2 ** 32 * samples.length)];
  }
  const estimates = percentiles.map(() => []);
  for (let i = 0; i < bootstrap.resamples; i++) {
    const sample = Array.from({length: samples.length}, draw).sort(numeric);
    percentiles.forEach((p, j) => estimates[j].push(rank(sample, p)));
  }
  const result = { count: samples.length, ci95: {} };
  percentiles.forEach((p, j) => {
    const key = 'p' + p;
    const replicates = estimates[j].sort(numeric);
    result[key] = rank(sorted, p);
    result.ci95[key] = [rank(replicates, 2.5), rank(replicates, 97.5)];
  });
  return result;
}

const latencyLimits = {
  warm_tab_switch: [2, 8],
  cold_open_regular: [12, 30],
  cold_open_fast_native: [35, 75],
  cold_open_virtualized: [12, 25],
  markdown_preview_mode_switch: [16, 45],
  markdown_width_mode_switch: [2, 8],
  multi_project_switch: [16, 45],
  markdown_minified_render: [null, 15],
};

export function memoryMetrics(stages) {
  const stageBytes = name => stages[name]?.complete === true ? stages[name].totalFootprintBytes : null;
  const one = stageBytes('stage0_one');
  const steady = stageBytes('stage1_steady');
  const closed = stageBytes('stage2_after_close');
  const sequence = ['stage0_one', 'stage0_two', 'stage0_three', 'stage0_four', 'stage1_one_preview'].map(stageBytes);
  const h2 = stage => stages[stage]?.complete ? stages[stage].categories?.WebContent?.footprintBytes : null;
  const onePreview = h2('stage1_one_preview'), threePreviews = h2('stage1_steady');
  return {
    steadyMiB: Number.isFinite(steady) ? steady / mib : null,
    recoveryPercent: [one, steady, closed].every(Number.isFinite) && steady > one
      ? 100 * (steady - closed) / (steady - one) : null,
    marginalProjectMiB: sequence.slice(1).map((n, i) =>
      [n, sequence[i]].every(Number.isFinite) ? (n - sequence[i]) / mib : null),
    webContentOneToThreeDeltaMiB: [onePreview, threePreviews].every(Number.isFinite)
      ? (threePreviews - onePreview) / mib : null,
  };
}

function comparisonFailures(report, baseline) {
  if (baseline?.benchmark !== report.benchmark || baseline?.schemaVersion !== report.schemaVersion) {
    return ['incompatible benchmark or schema version'];
  }
  if (report.scope !== baseline.scope) return ['incompatible benchmark scope'];
  const fields = ['workload', 'warmup', 'iterations', 'platform', 'cpu', 'ramBytes'];
  return fields.filter(key => report.config?.[key] == null ||
    JSON.stringify(report.config[key]) !== JSON.stringify(baseline.config?.[key]))
    .map(key => 'incompatible ' + key);
}

function matchingCore(report) {
  const core = report.core, stamp = core?.provenance;
  return stamp?.configuration === 'release' && typeof stamp.dirty === 'boolean' &&
    stamp.revision === report.head && typeof report.head === 'string' &&
    /^[a-f0-9]{64}$/.test(core.sha256) && stamp.sha256 === core.sha256;
}

export function compareReports(current, baseline) {
  const incompatible = comparisonFailures(current, baseline);
  const changes = {};
  function diff(key, before, after) {
    const present = Number.isFinite(before) && Number.isFinite(after);
    changes[key] = { before: before ?? null, after: after ?? null,
      delta: present ? after - before : null, percent: present && before !== 0 ? 100 * (after - before) / before : null };
  }
  for (const name of new Set([...Object.keys(baseline.metrics ?? {}), ...Object.keys(current.metrics)])) {
    for (const p of percentiles) {
      const key = 'p' + p;
      diff(name + '.' + key, baseline.metrics?.[name]?.[key], current.metrics[name]?.[key]);
    }
  }
  for (const key of ['steadyMiB', 'recoveryPercent', 'webContentOneToThreeDeltaMiB']) {
    diff('memory.' + key, baseline.memory?.[key], current.memory[key]);
  }
  return { incompatible, changes };
}

// Missing evidence is an explicit failure in verify mode, including phase-dependent policies.
export function checkSLOs(report, baseline) {
  const gates = [];
  const check = (name, ok, observed, requirement) =>
    gates.push({ name, pass: ok === true, observed: observed ?? null, requirement });
  function upper(name, value, limit) {
    check(name, Number.isFinite(value) && value <= limit, value, '<= ' + limit);
  }
  function lower(name, value, limit) {
    check(name, Number.isFinite(value) && value >= limit, value, '>= ' + limit);
  }
  const {metrics, memory, config, identity} = report;
  check('matching Release core', matchingCore(report), report.core?.provenance,
    'Release build at checkout HEAD with matching SHA-256');
  check('clean core build', report.core?.provenance?.dirty === false, report.core?.provenance?.dirty, 'dirty flag false');
  if (baseline) {
    const issues = comparisonFailures(report, baseline);
    check('matched comparison workload', issues.length === 0, issues, 'matching scope, machine and workload');
  }
  lower('warmup', config.warmup, 5);
  lower('iterations', config.iterations, 50);
  for (const [name, [median, tail]] of Object.entries(latencyLimits)) {
    if (report.scope === 'core-only' && name !== 'markdown_minified_render') continue;
    const metric = metrics[name];
    lower(name + '.samples', metric?.count, config.iterations);
    if (median != null) upper(name + '.p50_ms', metric?.p50, median);
    upper(name + '.p99_ms', metric?.p99, tail);
  }
  upper('HTML byte inflation', metrics.markdown_minified_render?.htmlInflationRatio, 3);
  check('Markdown text fidelity', metrics.markdown_minified_render?.verbatim === true,
    metrics.markdown_minified_render?.verbatim, 'verbatim source text');
  if (report.scope === 'core-only') return gates;
  check('clean release HEAD', identity.dirty === false && identity.revision === report.head &&
    report.releaseBuild === true, identity, 'Release app built from clean HEAD');
  const mixed = report.stages.stage1_mixed_tools;
  const tools = report.mixedTools;
  check('mixed terminal, Git, SQLite and LSP workload',
    mixed?.complete && tools?.terminal && tools.gitHistory && tools.sqlite && tools.goplsReady &&
    mixed.categories.git?.count > 0 && mixed.categories.LSP?.count > 0 &&
    mixed.processes.some(isDatabaseSidecar),
    tools, 'operational tools and attributed Git, database and language-server processes');
  lower('h1_markdown_split_rebuild_ms.samples', metrics.h1_markdown_split_rebuild_ms?.count, config.iterations);
  check('fast native insert and undo', metrics.cold_open_fast_native?.fastNativeUndoVerified === true,
    metrics.cold_open_fast_native?.fastNativeUndoVerified, 'restored exact original');
  lower('first virtualized page lines', metrics.cold_open_virtualized?.virtualizedFirstPageLines, 60);
  for (const key of ['mermaidRenderCountDelta', 'domPatchCountDelta']) {
    const value = metrics.markdown_width_mode_switch?.[key];
    check(key, value === 0, value, 'zero across every transition');
  }
  check('maxMainThreadBlockMs', Number.isFinite(report.maxMainThreadBlockMs) && report.maxMainThreadBlockMs < 16,
    report.maxMainThreadBlockMs, '< 16');
  upper('steady footprint MiB', memory.steadyMiB, 650);
  lower('recovered incremental footprint %', memory.recoveryPercent, 70);
  for (let i = 0; i < 4; i++) upper('project ' + (i + 2) + ' marginal MiB', memory.marginalProjectMiB?.[i], 40);
  const reference = baseline?.memory?.steadyMiB;
  const comparable = baseline && !comparisonFailures(report, baseline).length && baseline.mode === 'baseline' &&
    matchingCore(baseline) && baseline.core.provenance.dirty === false && baseline.releaseBuild === true &&
    baseline.identity?.dirty === false && baseline.identity.revision === baseline.head;
  const reduction = comparable && Number.isFinite(reference) && reference > 0 && Number.isFinite(memory.steadyMiB)
    ? 100 * (reference - memory.steadyMiB) / reference : null;
  lower('reduction vs matched clean baseline %', reduction, 65);
  const idle = report.stages.stage3_precision_idle;
  if (idle || report.precisionIdleVerified) {
    const backgroundCount = idle?.complete && report.precisionIdleVerified === true
      ? idle.processes.filter(p => (p.category === 'LSP' || isDatabaseSidecar(p)) &&
        p.projectIndex !== 0).length : null;
    upper('precision idle background LSP and database workers', backgroundCount, 0);
  }
  if (report.policy) {
    upper('global warm editor bytes', report.policy.warmEditorBytes, 24 * mib);
    upper('global warm editor views including eviction', report.policy.warmEditorViews, 16);
    upper('steady index cache bytes', report.policy.indexCacheBytes, 256 * mib);
    check('evicted index ownership', report.policy.evictedStrongReferences === 0,
      report.policy.evictedStrongReferences, '0 strong references');
  }
  return gates;
}

export function markdownReport(report) {
  const rows = ['# MacIDEA multi-project performance', '',
    report.identity.version
      ? `Build ${report.identity.version} at \`${report.identity.revision}\` (dirty ${report.identity.dirty}).`
      : `Core-only run at checkout \`${report.head}\`.`,
    '', '| Latency (ms) | Samples | p50 [95% CI] | p95 [95% CI] | p99 [95% CI] |',
    '|---|---:|---:|---:|---:|'];
  for (const [name, metric] of Object.entries(report.metrics)) {
    const cells = percentiles.map(p => {
      const key = 'p' + p;
      return metric.ci95 ? metric[key].toFixed(2) + ' [' + metric.ci95[key].map(n => n.toFixed(2)).join(', ') + ']' : '—';
    });
    rows.push('| ' + [name, metric.count ?? metric.status, ...cells].join(' | ') + ' |');
  }
  const formatMiB = bytes => Number.isFinite(bytes) ? (bytes / mib).toFixed(1) : 'unavailable';
  if (report.slowReader) {
    rows.push('', '## Slow-reader LSP probe', '',
      'Synchronous caller pending while the child paused its ' + report.slowReader.documentBytes +
      '-byte document body: ' + report.slowReader.callerPendingWhileBodyPaused +
      '. FFI duration: ' + report.slowReader.ffiMilliseconds.toFixed(2) + ' ms.');
  }
  if (report.scope !== 'core-only') rows.push('', '| Memory stage | Process class | Count | Physical footprint (MiB) | RSS (MiB) |', '|---|---|---:|---:|---:|');
  for (const [name, stage] of Object.entries(report.stages)) {
    rows.push(`| ${name} | Total | ${stage.processes.length} | ${formatMiB(stage.totalFootprintBytes)} | ${formatMiB(stage.totalRSSBytes)} |`);
    for (const [category, group] of Object.entries(stage.categories)) {
      rows.push(`| ${name} | ${category} | ${group.count} | ${formatMiB(group.footprintBytes)} | ${formatMiB(group.rssBytes)} |`);
    }
  }
  rows.push('', '## Search index snapshots', '', '| Repository | Status | Compressed bytes | Uncompressed bytes |', '|---|---|---:|---:|');
  for (const snapshot of report.snapshots) {
    rows.push(`| ${snapshot.repo.replaceAll('|', '\\|')} | ${snapshot.status} | ${snapshot.compressedBytes ?? '—'} | ${snapshot.uncompressedBytes ?? '—'} |`);
  }
  if (report.scope !== 'core-only') rows.push('', 'Recovery of incremental footprint: ' + (report.memory.recoveryPercent?.toFixed(1) ?? 'unavailable') + '%.');
  if (report.deferred?.length) rows.push('', '## Deferred measurements', '', ...report.deferred.map(item => '- ' + item));
  rows.push('', '## Acceptance gates', '', '| Gate | Observed | Requirement | Result |', '|---|---|---|---|');
  for (const gate of report.gates) {
    const observed = gate.observed == null ? 'unavailable' : typeof gate.observed === 'object' ? JSON.stringify(gate.observed) : gate.observed;
    rows.push(`| ${gate.name} | ${observed} | ${gate.requirement} | ${gate.pass ? 'pass' : 'fail'} |`);
  }
  if (report.comparison) {
    rows.push('', '## Comparison', '', '| Metric | Baseline | Current | Change (%) |', '|---|---:|---:|---:|');
    for (const [key, change] of Object.entries(report.comparison.changes)) {
      rows.push(`| ${key} | ${change.before ?? '—'} | ${change.after ?? '—'} | ${change.percent?.toFixed(2) ?? '—'} |`);
    }
    rows.push(...report.comparison.incompatible.map(reason => '- ' + reason));
  }
  return rows.join('\n') + '\n';
}
