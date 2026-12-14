#!/usr/bin/env node
import { execFileSync, spawn } from 'node:child_process';
import { createHash } from 'node:crypto';
import { accessSync, constants, existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';
import { measureCore, prepareFixtures } from './lib/bench-multi-project-fixtures.mjs';
import { attribute, macideaPids, prelaunchWebKit, processTable, sampleFootprint, track } from './lib/bench-multi-project-processes.mjs';
import { bootstrap, checkSLOs, compareReports, markdownReport, memoryMetrics, summarize } from './lib/bench-multi-project-report.mjs';

const root = fileURLToPath(new URL('../', import.meta.url));
const standardStages = ['stage0_one', 'stage0_two', 'stage0_three', 'stage0_four', 'stage1_one_preview', 'stage1_steady',
  'stage1_mixed_tools', 'stage2_after_close'];
const help = [
  'Usage: scripts/bench-multi-project-e2e.mjs [options]',
  '  --app <path>           MacIDEA.app (default /Applications/MacIDEA.app)',
  '  --core-lib <path>      Release dylib from build-rust-core.sh (keep its .build.json alongside it)',
  '  --repos-dir <dir>      Private clones of local Git repositories, plus synthetic fixtures',
  '  --warmup <n>           Warmup rounds (default 5)',
  '  --iterations <n>       Measured rounds (default 50)',
  '  --json <path>          JSON report (default .artifacts/multi-project-e2e.json)',
  '  --markdown <path>      Markdown report (default beside JSON)',
  '  --compare <file>       Compare against a previous JSON report',
  '  --mode baseline|verify Record observations, or fail on any unmet SLO',
  '  --keep-fixtures        Retain temporary workspaces, caches, and isolated homes',
  '  --skip-app-launch      Measure only the Rust core',
  '  -h, --help             Show this help',
  '  Set MACIDEA_BENCH_PRECISION_IDLE=1 to measure background worker teardown.',
  '  Set MACIDEA_BENCH_GOPLS or put gopls on PATH for the mixed-workload LSP capture.',
].join('\n');

function json(file) { return JSON.parse(readFileSync(file, 'utf8')); }
function output(file, data) {
  mkdirSync(path.dirname(file), { recursive: true });
  writeFileSync(file, data);
}
function command(binary, args) {
  return execFileSync(binary, args, { encoding: 'utf8', timeout: 10_000, cwd: root }).trim();
}
function goServer() {
  if (process.env.MACIDEA_BENCH_GOPLS) return realpathSync(process.env.MACIDEA_BENCH_GOPLS);
  for (const dir of (process.env.PATH ?? '').split(path.delimiter).filter(Boolean)) {
    const candidate = path.resolve(dir, 'gopls');
    try { accessSync(candidate, constants.X_OK); return realpathSync(candidate); } catch { /* next PATH entry */ }
  }
  return null;
}
function options(args) {
  const values = {};
  const withValue = new Set(['app', 'core-lib', 'repos-dir', 'warmup', 'iterations', 'json', 'markdown', 'compare', 'mode']);
  for (let i = 0; i < args.length; i++) {
    const arg = args[i];
    if (arg === '-h' || arg === '--help') { values.help = true; continue; }
    const key = arg.slice(2);
    if (!arg.startsWith('--')) throw Error('Unexpected argument ' + arg);
    if (key === 'keep-fixtures' || key === 'skip-app-launch') values[key] = true;
    else if (withValue.has(key)) {
      if (!args[i + 1] || args[i + 1].startsWith('--')) throw Error('Missing value for ' + arg);
      values[key] = args[++i];
    } else throw Error('Unknown option ' + arg);
  }
  for (const [key, fallback, min] of [['warmup', 5, 0], ['iterations', 50, 1]]) {
    const value = values[key] ?? String(fallback);
    if (!/^\d+$/.test(value) || Number(value) < min || Number(value) > 10000) throw Error('Invalid --' + key);
    values[key] = Number(value);
  }
  values.mode ??= 'baseline';
  if (!['baseline', 'verify'].includes(values.mode)) throw Error('Unknown --mode ' + values.mode);
  return values;
}

function appIdentity(app, head) {
  const plist = JSON.parse(command('/usr/bin/plutil', ['-convert', 'json', '-o', '-', path.join(app, 'Contents/Info.plist')]));
  const { CFBundleShortVersionString: version, MacIDEABuildGitRevision: revision, MacIDEABuildGitDirty: dirty } = plist;
  if (!version || typeof version !== 'string' || typeof dirty !== 'boolean' || revision !== head) {
    throw Error('Expected app version, boolean dirty flag and checkout HEAD ' + head +
      ' (found ' + JSON.stringify({ version, revision, dirty }) + ')');
  }
  return { version, revision, dirty };
}

function signalPid(pid, signal) {
  try { process.kill(pid, signal); } catch (error) { if (error.code !== 'ESRCH') throw error; }
}

export async function runScenario(app, scenario, fixtures, temp, config, signal) {
  signal.throwIfAborted();
  const measurePrecisionIdle = scenario === 'memory_5repos' && config.measurePrecisionIdle === true;
  const stages = measurePrecisionIdle
    ? [...standardStages.slice(0, -1), 'stage3_precision_idle', 'stage2_after_close'] : standardStages;
  const home = path.join(temp, scenario);
  const handoffDirectory = path.join(home, 'handoff');
  for (const dir of ['Library/Application Support', 'Library/Preferences', 'Library/Logs', 'Library/Caches',
    '.config', '.cache', '.local/share', 'tmp', 'handoff']) mkdirSync(path.join(home, dir), { recursive: true });
  const manifest = path.join(home, 'config.json'), result = path.join(home, 'result.json');
  output(manifest, JSON.stringify({ ...fixtures, measurePrecisionIdle, handoffDirectory, warmup: config.warmup, iterations: config.iterations }));
  const before = prelaunchWebKit(processTable());
  const known = new Map(), responsible = new Map(), captures = {};
  const env = { ...process.env, HOME: home, CFFIXED_USER_HOME: home, __CFPREFERENCES_AVOID_DAEMON: '1', TMPDIR: path.join(home, 'tmp'),
    XDG_CONFIG_HOME: path.join(home, '.config'), XDG_DATA_HOME: path.join(home, '.local/share'),
    XDG_CACHE_HOME: path.join(home, '.cache'), MACIDEA_SEARCH_INDEX_CACHE_DIR: path.join(home, '.cache/index'),
    GOPATH: path.join(home, 'go'), GOMODCACHE: path.join(home, 'go/pkg/mod'), GOCACHE: path.join(home, '.cache/go-build'),
    GOPROXY: 'off', GOSUMDB: 'off', GOTOOLCHAIN: 'local', GOTELEMETRY: 'off', GOWORK: 'off',
    ...(config.gopls ? { MACIDEA_BENCH_GOPLS: config.gopls } : {}),
    MACIDEA_PERF_BENCH_SCENARIO: scenario, MACIDEA_PERF_BENCH_CONFIG: manifest, MACIDEA_PERF_BENCH_OUTPUT: result };
  const child = spawn(path.join(app, 'Contents/MacOS/MacIDEA'), ['-AppleLanguages', '(en)', '-ApplePersistenceIgnoreState', 'YES'],
    { cwd: home, env, detached: true, stdio: ['ignore', 'ignore', 'pipe'] });
  let stderr = '', started = false, ended = false, failure;
  child.stderr.on('data', data => {
    stderr = (stderr + data.toString()).slice(-32_768);
    if (stderr.includes('MACIDEA_E2E_BENCH_EVENT start ' + scenario)) started = true;
  });
  const closed = new Promise(resolve => {
    child.once('error', e => { failure = e; });
    child.once('close', () => { ended = true; resolve(); });
  });
  const host = child.pid;
  const owned = () => track(processTable(), host, before, known, responsible);
  const start = performance.now();
  const limit = (scenario === 'latency' ? 600 + 120 * (config.warmup + config.iterations) : 1200) * 1000;
  try {
    let nextScan = start;
    while (!ended) {
      signal.throwIfAborted();
      if (performance.now() - start > (started ? limit : 60_000)) throw Error(scenario + ' exceeded its deadline');
      if (host && performance.now() >= nextScan) {
        owned();
        nextScan = performance.now() + 1000;
      }
      const stage = stages[Object.keys(captures).length];
      if (scenario === 'memory_5repos' && stage && existsSync(path.join(handoffDirectory, stage + '.ready'))) {
        const ready = json(path.join(handoffDirectory, stage + '.ready'));
        if (ready.pid !== host) throw Error('Unexpected stage owner');
        const footprintFile = path.join(handoffDirectory, stage + '.json');
        const rows = owned();
        if (!rows.some(row => row.pid === host)) throw Error('Host exited before footprint capture');
        captures[stage] = { ...ready, ...sampleFootprint(rows, footprintFile, ready.previews) };
        console.error(stage + ': ' + rows.length + ' attributed processes, footprint ' +
          (captures[stage].complete ? 'complete' : 'incomplete'));
        writeFileSync(path.join(handoffDirectory, stage + '.ack'), '', { flag: 'wx' });
      }
      await delay(100, undefined, { signal });
    }
    if (failure) throw failure;
    const reply = existsSync(result) ? json(result) : {};
    if (child.exitCode !== 0 || reply.error || reply.scenario !== scenario ||
        (scenario === 'memory_5repos' && Object.keys(captures).length !== stages.length)) {
      throw Error(scenario + ' failed: ' + (reply.error ?? stderr.slice(-2000)));
    }
    return { ...reply, stages: captures, attribution: { host, preExistingWebKit: before,
      candidateResponsiblePids: Object.fromEntries(responsible),
      method: 'PPID ancestry or private process group; new launchd WebKit requires a PID registered in the host launchd service domain or a matching Darwin responsible PID. PID and start time identify observed processes.' } };
  } finally {
    if (!ended && host) {
      // Capture children with a private process group while their parent still exists.
      try { owned(); } catch (error) { console.error('Final process discovery: ' + error.message); }
      signalPid(-host, 'SIGTERM');
    }
    const deadline = performance.now() + 6000;
    while (host) {
      const surviving = attribute(processTable(), host, before, {}, known);
      if (!surviving.length && ended) break;
      if (performance.now() >= deadline) throw Error('Scenario teardown failed for PIDs ' + surviving.map(p => p.pid));
      if (performance.now() + 3500 > deadline) {
        for (const row of surviving) signalPid(row.pid, 'SIGKILL');
      }
      await delay(100);
    }
    await closed;
    output(path.join(home, 'stderr-tail.log'), stderr);
  }
}

function addLatency(report, latency) {
  for (const [key, values] of Object.entries(latency.samples)) report.metrics[key] = { samplesMs: values, ...summarize(values) };
  report.metrics.cold_open_fast_native.fastNativeUndoVerified = latency.fastNativeUndoVerified;
  report.metrics.cold_open_virtualized.virtualizedFirstPageLines = latency.virtualizedFirstPageLines;
  if (latency.widthSupported) {
    Object.assign(report.metrics.markdown_width_mode_switch, { mermaidRenderCountDelta: latency.mermaidRenderCountDelta,
      domPatchCountDelta: latency.domPatchCountDelta });
  } else report.metrics.markdown_width_mode_switch = { status: 'unsupported in target build' };
  report.maxMainThreadBlockMs = latency.maxMainThreadBlockMs;
}

export function releaseCorePath(targetDir, triple) {
  const library = 'release/libmacidea_core.dylib';
  const targeted = path.resolve(root, targetDir, triple, library);
  return existsSync(targeted) ? targeted : path.resolve(root, targetDir, library);
}

export async function main(args) {
  const opts = options(args);
  if (opts.help) { console.log(help); return; }
  const target = opts.app ?? (opts['skip-app-launch'] ? null : process.env.MACIDEA_BENCH_APP ?? '/Applications/MacIDEA.app');
  const app = target ? realpathSync(target) : null;
  const head = command('git', ['rev-parse', 'HEAD']);
  const identity = app ? appIdentity(app, head) : { version: null, revision: null, dirty: null };
  // build-macos.sh translates the packaging Swift triple into this Cargo target.
  const triple = process.arch === 'arm64' ? 'aarch64-apple-darwin' : 'x86_64-apple-darwin';
  const targetDir = process.env.MACIDEA_RUST_TARGET_DIR || path.join(root, 'rust/target/macos');
  const core = realpathSync(opts['core-lib'] ?? process.env.MACIDEA_BENCH_CORE_LIB ??
    releaseCorePath(targetDir, triple));
  const baseline = opts.compare ? json(opts.compare) : null;
  const jsonFile = opts.json ?? path.join(root, '.artifacts/multi-project-e2e.json');
  const markdown = opts.markdown ?? jsonFile.replace(/(?:\.json)?$/, '.md');
  if (new Set([jsonFile, markdown, ...(opts.compare ? [opts.compare] : [])].map(p => path.resolve(p))).size !== (opts.compare ? 3 : 2)) {
    throw Error('Report and comparison paths must be distinct');
  }
  const originalPids = macideaPids();
  const temp = realpathSync(mkdtempSync(path.join(os.tmpdir(), 'macidea-phase0-')));
  const controller = new AbortController();
  const interrupt = () => controller.abort(Error('Benchmark interrupted'));
  process.on('SIGINT', interrupt);
  process.on('SIGTERM', interrupt);
  try {
    const { signal } = controller;
    const fixtures = await prepareFixtures(temp, opts['repos-dir'] ?? process.env.MACIDEA_BENCH_REPOS_DIR, signal, opts['skip-app-launch']);
    const config = { warmup: opts.warmup, iterations: opts.iterations, workload: fixtures.projectsMetadata,
      measurePrecisionIdle: process.env.MACIDEA_BENCH_PRECISION_IDLE === '1',
      gopls: opts['skip-app-launch'] ? null : goServer(),
      platform: os.type() + ' ' + os.release() + ' ' + os.arch(), cpu: os.cpus()[0].model, ramBytes: os.totalmem(),
      swift: command('swift', ['--version']), rust: command('rustc', ['--version']),
      pageCache: 'OS page cache retained after fixture generation; cold denotes a closed editor tab' };
    // Use the exact bytes that were hashed even if a concurrent build replaces its product.
    const library = readFileSync(core);
    const sha256 = createHash('sha256').update(library).digest('hex');
    const provenance = existsSync(core + '.build.json') ? json(core + '.build.json') : null;
    const measured = path.join(temp, 'libmacidea_core.dylib');
    writeFileSync(measured, library, { flag: 'wx' });
    const data = await measureCore(measured, fixtures, temp, config.warmup, config.iterations, signal);
    const report = { benchmark: 'macidea-multi-project-e2e', schemaVersion: 2, mode: opts.mode, head, identity,
      scope: opts['skip-app-launch'] ? 'core-only' : 'full',
      releaseBuild: null, app, core: { path: core, sha256, provenance },
      config, bootstrap, snapshots: data.snapshots, slowReader: data.slowReader, metrics: {}, stages: {}, attribution: {} };
    report.metrics.markdown_minified_render = { ...data.markdown, ...summarize(data.markdown.samplesMs) };
    if (!opts['skip-app-launch']) {
      // Capture the pristine workspace inventory before latency generates watcher bursts.
      const memory = await runScenario(app, 'memory_5repos', fixtures, temp, config, signal);
      const latency = await runScenario(app, 'latency', fixtures, temp, config, signal);
      addLatency(report, latency);
      report.stages = memory.stages;
      report.attribution = { latency: latency.attribution, memory: memory.attribution };
      report.releaseBuild = latency.releaseBuild === true && memory.releaseBuild === true;
      report.precisionIdleVerified = memory.precisionIdleVerified;
      report.mixedTools = memory.mixedTools;
      report.policy = memory.policy;
      const idle = memory.stages.stage3_precision_idle;
      if (config.measurePrecisionIdle) {
        report.precisionIdleVerified = memory.precisionIdleVerified === true && idle?.complete === true &&
          !idle.processes.some(p => p.category === 'LSP' || /macidea-db-sidecar/.test(p.executable ?? ''));
      }
      report.deferred = config.measurePrecisionIdle ? [] : ['Precision idle was not requested.'];
    }
    report.memory = memoryMetrics(report.stages);
    report.gates = checkSLOs(report, baseline);
    if (baseline) report.comparison = compareReports(report, baseline);
    signal.throwIfAborted();
    output(jsonFile, JSON.stringify(report, null, 2) + '\n');
    output(markdown, markdownReport(report));
    const failed = report.gates.filter(g => !g.pass).length;
    console.log(jsonFile + ' — ' + failed + ' unmet gates');
    if (opts.mode === 'verify' && failed) process.exitCode = 1;
  } finally {
    try {
      if (opts['keep-fixtures']) console.error('Retained fixtures in ' + temp);
      else rmSync(temp, { recursive: true, force: true });
      const leftover = macideaPids().filter(pid => !originalPids.includes(pid));
      if (leftover.length) throw Error('New MacIDEA or sidecar PIDs still running: ' + leftover);
    } finally {
      process.removeListener('SIGINT', interrupt);
      process.removeListener('SIGTERM', interrupt);
    }
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try { await main(process.argv.slice(2)); }
  catch (error) { console.error(error.message); process.exitCode = 1; }
}
