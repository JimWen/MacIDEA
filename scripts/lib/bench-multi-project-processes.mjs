import { execFileSync, spawnSync } from 'node:child_process';
import { existsSync, readFileSync } from 'node:fs';
import path from 'node:path';

const columns = ['host', 'WebContent', 'WebKit.GPU', 'WebKit.Networking', 'sidecar', 'LSP', 'git', 'other'];

const scriptRuntime = /^(?:node|python(?:\d+(?:\.\d+)*)?)$/;

export function category(executable, args = '') {
  const name = path.basename(executable);
  if (/^com\.apple\.WebKit\.WebContent(?:\.|$)/.test(name)) return 'WebContent';
  if (/^com\.apple\.WebKit\.GPU(?:\.|$)/.test(name)) return 'WebKit.GPU';
  if (/^com\.apple\.WebKit\.Networking(?:\.|$)/.test(name)) return 'WebKit.Networking';
  if (/^macidea-/.test(name)) return 'sidecar';
  if (/^(gopls|rust-analyzer|sourcekit-lsp|clangd|pylsp|pyright-langserver|typescript-language-server|basedpyright-langserver|vtsls)$/.test(name)) return 'LSP';
  if (scriptRuntime.test(name) && /(?:^|[\s/])(?:typescript-language-server|vtsls|(?:based)?pyright-langserver|(?:based)?pyright\.langserver|tsserver\.js)(?=$|[\s/])/.test(args)) return 'LSP';
  if (/^git($|-)/.test(name)) return 'git';
  return 'other';
}

const isWebKit = p => ['WebContent', 'WebKit.GPU', 'WebKit.Networking'].includes(category(p.executable));
const identity = p => p.pid + '/' + p.start;
export function processTable() {
  const raw = execFileSync('/bin/ps', ['-Aww', '-o', 'pid=,ppid=,pgid=,rss=,lstart=,comm='], {
    env: { ...process.env, LC_ALL: 'C' }, encoding: 'utf8', timeout: 3000, maxBuffer: 8 << 20,
  });
  return raw.trimEnd().split('\n').map(line => {
    const m = /^\s*(\d+)\s+(\d+)\s+(\d+)\s+(\d+)\s+(\w{3}\s+\w{3}\s+\d+\s+[\d:]+\s+\d{4})\s+(.+)$/.exec(line);
    if (!m) throw Error('Unrecognized ps process row');
    return { pid: +m[1], ppid: +m[2], pgid: +m[3], rssBytes: +m[4] * 1024, start: m[5], executable: m[6] };
  });
}

export function prelaunchWebKit(table) {
  return table.filter(isWebKit).map(identity);
}

// launchd parents XPC services. Darwin records their responsible PID independently of PPID.
// A newly appearing browser helper alone is never evidence of ownership.
function responsiblePids(rows) {
  if (!rows.length) return {};
  const code = [
    'import ctypes, json, sys',
    'f = ctypes.CDLL(None).responsibility_get_pid_responsible_for_pid',
    'print(json.dumps({p:f(int(p)) for p in sys.argv[1:]}))',
  ].join('\n');
  return JSON.parse(execFileSync('/usr/bin/python3', ['-I', '-c', code, ...rows.map(p => String(p.pid))],
    { encoding: 'utf8', timeout: 3000 }));
}

export function webKitServicePids(domain) {
  const services = domain.match(/^\s*services = \{\n([\s\S]*?)^\s*\}/m)?.[1] ?? '';
  return new Set([...services.matchAll(/^\s*([1-9]\d*)\s+\S+\s+com\.apple\.WebKit\.(?:WebContent|GPU|Networking)(?:\.[\w.-]+)?\s*$/gm)]
    .map(match => Number(match[1])));
}

export function attribute(table, host, previousWebKit, responsible, known = new Map(), services = new Set()) {
  const byPid = new Map(table.map(p => [p.pid, p]));
  const selected = new Map();
  function owner(p) {
    if (previousWebKit.includes(identity(p))) return;
    if (p.pid === host) return 'launched host';
    if (known.has(identity(p))) return known.get(identity(p));
    if (p.pgid === host) return 'host process group';
    const seen = new Set([p.pid]);
    for (let parent = p.ppid; byPid.has(parent) && !seen.has(parent); parent = byPid.get(parent).ppid) {
      if (parent === host || known.has(identity(byPid.get(parent)))) return 'host descendant';
      seen.add(parent);
    }
    if (isWebKit(p) && services.has(p.pid)) return 'new XPC registered in host launchd PID domain';
    if (isWebKit(p) && responsible[p.pid] === host) return 'new XPC with host responsible PID';
  }
  for (const row of table) {
    const evidence = owner(row);
    if (evidence) selected.set(identity(row), { ...row, category: row.pid === host ? 'host' : category(row.executable), evidence });
  }
  return [...selected.values()];
}

export function track(table, host, before, known, details) {
  const candidates = table.filter(p => isWebKit(p) && !before.includes(identity(p)));
  const unknown = candidates.filter(p => !details.has(identity(p)));
  const owners = responsiblePids(unknown);
  for (const p of unknown) if (owners[p.pid] > 0) details.set(identity(p), owners[p.pid]);
  const responsible = Object.fromEntries(candidates.map(p => [p.pid, details.get(identity(p))]));
  // A directly launched GUI can inherit the terminal's responsible PID. Its launchd
  // PID domain still lists the individual WebKit XPC instances registered for this app.
  let services = new Set();
  if (candidates.length && table.some(p => p.pid === host)) {
    const domain = spawnSync('/bin/launchctl', ['print', 'pid/' + host], { encoding: 'utf8', timeout: 3000 });
    if (domain.status === 0) services = webKitServicePids(domain.stdout);
  }
  const rows = attribute(table, host, before, responsible, known, services);
  for (const p of rows) known.set(identity(p), p.evidence);
  return rows;
}

export function sampleFootprint(rows, file, expectedPreviews, runFootprint = spawnSync) {
  // A shebang launcher appears as node/python in ps. Inspect only our interpreters
  // and retain the derived category; never serialize arbitrary command arguments.
  for (const row of rows.filter(p => scriptRuntime.test(path.basename(p.executable)))) {
    const cmd = spawnSync('/bin/ps', ['-ww', '-p', String(row.pid), '-o', 'args='], { encoding: 'utf8', timeout: 1000 });
    if (cmd.status === 0) row.category = category(row.executable, cmd.stdout);
  }
  const capture = runFootprint('/usr/bin/footprint', [
    ...rows.flatMap(p => ['--pid', String(p.pid)]), '--noCategories', '--format', 'bytes', '--json', file,
  ], { encoding: 'utf8', timeout: 25_000, maxBuffer: 4 << 20 });
  let raw;
  try {
    if (capture.error) throw capture.error;
    if (capture.status !== 0) throw Error('footprint exited with status ' + capture.status);
    if (!existsSync(file)) throw Error('footprint produced no JSON output');
    raw = JSON.parse(readFileSync(file, 'utf8'));
    if (!Array.isArray(raw?.processes)) throw Error('footprint output is missing processes');
  } catch (error) {
    raw = { processes: [], errors: [error.message] };
  }
  const values = new Map(raw.processes.map(p => [p.pid, p.auxiliary?.phys_footprint]));
  const categories = Object.fromEntries(columns.map(c => [c, { count: 0, footprintBytes: 0, rssBytes: 0 }]));
  let complete = capture.status === 0 && rows.some(p => p.category === 'host') &&
    (!expectedPreviews || rows.some(p => p.category === 'WebContent'));
  let totalFootprintBytes = 0, totalRSSBytes = 0;
  const processes = rows.map(row => {
    const value = values.get(row.pid);
    const bytes = Number.isFinite(value) && value >= 0 ? value * raw['bytes per unit'] : null;
    const column = categories[row.category];
    column.count++;
    column.rssBytes += row.rssBytes;
    totalRSSBytes += row.rssBytes;
    if (bytes == null || !Number.isFinite(bytes)) {
      complete = false;
      column.footprintBytes = null;
    } else {
      totalFootprintBytes += bytes;
      if (column.footprintBytes != null) column.footprintBytes += bytes;
    }
    return { ...row, footprintBytes: bytes };
  });
  return { complete, processes, categories, totalRSSBytes, totalFootprintBytes: complete ? totalFootprintBytes : null,
    errors: raw.errors, warnings: raw.warnings };
}

export function macideaPids() {
  const r = spawnSync('/usr/bin/pgrep', ['-x', 'MacIDEA|macidea-.*'], { encoding: 'utf8', timeout: 3000 });
  if (r.status === 1) return [];
  if (r.status !== 0) throw r.error ?? Error('pgrep failed: ' + r.stderr);
  return r.stdout.trim().split(/\s+/).map(Number);
}
