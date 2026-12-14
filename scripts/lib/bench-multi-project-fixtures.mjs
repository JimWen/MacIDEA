// These workspaces are disposable. Never add benchmark files or trigger watcher events in an input checkout.
import { spawn } from 'node:child_process';
import { existsSync, mkdirSync, readdirSync, realpathSync, writeFileSync } from 'node:fs';
import path from 'node:path';
import { setImmediate as nextTurn } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';

const KiB = 1024;
const MiB = 1024 * KiB;
const names = ['k8s-sim', 'doris-qt-sim', 'nebulagraph-sim', 'service-a-sim', 'service-b-sim'];
const sourceCounts = [40_000, 3_000, 13_000, 6_000, 5_000];
const aliases = [/^(kubernetes|k8s)(-sim)?$/i, /^doris(-qt)?(-sim)?$/i, /^nebula(graph)?(-sim)?$/i,
  /^service-a(-sim)?$/i, /^service-b(-sim)?$/i];

// Git may spawn pack-objects/upload-pack. The group remains ours until the child's pipes close.
function run(command, args, { cwd, env = process.env, signal, timeout = 300_000 }) {
  signal?.throwIfAborted();
  return new Promise((resolve, reject) => {
    const child = spawn(command, args, { cwd, env, detached: true, stdio: ['ignore', 'pipe', 'pipe'] });
    let reason;
    function stop(error) {
      reason ??= error;
      if (child.pid) {
        try { process.kill(-child.pid, 'SIGKILL'); } catch (e) { if (e.code !== 'ESRCH') reason = e; }
      }
    }
    const abort = () => stop(signal.reason);
    signal?.addEventListener('abort', abort, { once: true });
    const watchdog = setTimeout(() => stop(new Error(`${command} exceeded ${timeout} ms`)), timeout);
    let bytes = 0;
    const collect = stream => {
      const chunks = [];
      stream.on('data', chunk => {
        bytes += chunk.length;
        if (bytes > 4 * MiB) stop(new Error(`${command} exceeded its output budget`));
        else chunks.push(chunk);
      });
      return chunks;
    };
    const stdout = collect(child.stdout);
    const stderr = collect(child.stderr);
    child.once('error', error => { reason ??= error; });
    child.once('close', code => {
      clearTimeout(watchdog);
      signal?.removeEventListener('abort', abort);
      if (reason) reject(reason);
      else if (code !== 0) reject(new Error(`${command} exited ${code}: ${Buffer.concat(stderr).toString().trim()}`));
      else resolve(Buffer.concat(stdout).toString());
    });
  });
}

function git(cwd, args, signal) {
  const env = Object.fromEntries(Object.entries(process.env).filter(([key]) => !key.startsWith('GIT_')));
  Object.assign(env, {
    GIT_CONFIG_NOSYSTEM: '1', GIT_CONFIG_GLOBAL: '/dev/null', GIT_ALLOW_PROTOCOL: 'file',
    GIT_TERMINAL_PROMPT: '0', GIT_AUTHOR_NAME: 'MacIDEA benchmark', GIT_COMMITTER_NAME: 'MacIDEA benchmark',
    GIT_AUTHOR_EMAIL: 'bench@example.invalid', GIT_COMMITTER_EMAIL: 'bench@example.invalid',
    GIT_AUTHOR_DATE: '2001-01-01T00:00:00Z', GIT_COMMITTER_DATE: '2001-01-01T00:00:00Z',
  });
  return run('git', ['-c', 'core.hooksPath=/dev/null', '-c', 'init.templateDir=', '-c', 'gc.auto=0',
    '-c', 'maintenance.auto=false', ...args], { cwd, env, signal });
}

function write(root, name, data) {
  const file = path.join(root, name);
  mkdirSync(path.dirname(file), { recursive: true });
  writeFileSync(file, data, { flag: 'wx' });
  return file;
}

function goFile(i) {
  return `package controller\n\n// Resource${i} holds the desired replicas of a scheduled deployment.\ntype Resource${i} struct { Desired, Ready int }\n\n// Reconcile${i} returns the pending change in capacity.\nfunc Reconcile${i}(r Resource${i}) int { return r.Desired - r.Ready }\nfunc NewResource${i}(n int) Resource${i} { return Resource${i}{Desired: n} }\n`;
}

function manifest(i) {
  return `apiVersion: apps/v1\nkind: Deployment\nmetadata:\n  name: service-${i}\nspec:\n  replicas: 3\n  template:\n    spec:\n      containers:\n      - name: worker\n        image: registry.example.invalid/worker:v1\n`;
}

function sourceFile(slot, i) {
  const group = Math.floor(i / 100);
  switch (slot) {
    case 0: {
      if (i >= 25_000 && i < 30_000) return [`manifests/cluster${group}/worker${i}.yaml`, manifest(i)];
      const tree = i < 25_000 ? `pkg/zone${group % 10}` : i < 38_000 ? 'vendor/k8s.io' : 'third-party/providers';
      return [`${tree}/controllers${group}/resource${i}.go`, goFile(i)];
    }
    case 1: {
      const dir = `deploy/cluster${group}/step${i}`;
      if (i % 3 === 0) return [`${dir}.sql`, `SELECT node, version FROM cluster_${group} WHERE replica = ${i};\n`];
      if (i % 3 === 1) return [`${dir}.yaml`, manifest(i)];
      return [`${dir}.sh`, `#!/bin/sh\nset -eu\nprintf '%s\\n' 'Checking replica ${i} in cluster ${group}'\n`];
    }
    case 2: {
      const tree = i < 10_000 ? 'src/graph/executor' : 'third-party/storage';
      return [`${tree}/shard${group}/node${i}.cpp`, `#include <cstdint>\nnamespace graph {\nstd::int64_t weight${i}(std::int64_t edges) { return edges + ${i}; }\n}\n`];
    }
    case 3: return [`internal/service${group}/handler${i}.go`, goFile(i)];
    default: return [`src/billing/region${group}/cost${i}.py`, `def cost_${i}(units: int, price: int) -> int:\n    """Calculate the charge for region ${group}."""\n    return units * price\n`];
  }
}

async function syntheticSources(slot, root, count, signal) {
  for (let i = 0; i < count; i++) {
    if (i % 128 === 0) { await nextTurn(); signal?.throwIfAborted(); }
    const [file, data] = sourceFile(slot, i);
    write(root, file, data);
  }
}

function markdownRunbook(name) {
  const parts = [`# ${name} deployment runbook\n\n![Service status](assets/status.png) ![Topology](assets/topology.svg)\n`];
  for (let i = 0; i < 12; i++) {
    parts.push(`\n## Rollout ${i}\n\nVerify capacity $Q = n \\times r$ before enabling traffic.\n\n` +
      '```mermaid\ngraph LR\n  FE[Frontend] --> BE[Storage]\n  BE --> ObjectStore\n```\n\n' +
      '| Node | Role | Zone | Health |\n|---|---|---|---|\n');
    for (let j = 0; j < 120; j++) parts.push(`| replica-${i}-${j} | storage | zone-${j % 3} | ready |\n`);
    parts.push('\n```sql\n');
    for (let j = 0; j < 60; j++) parts.push(`SELECT version, health FROM replicas WHERE shard = ${i} AND replica = ${j};\n`);
    parts.push('```\n');
  }
  return parts.join('');
}

// Fixed-size ASCII input. Keep complete lines (and therefore a usable viewport and valid source).
function sizedText(bytes, header, line, tailPrefix = '') {
  const count = Math.floor((bytes - header.length - tailPrefix.length - 1) / line.length);
  const text = header + line.repeat(count) + tailPrefix;
  return text + ' '.repeat(bytes - text.length - 1) + '\n';
}

function minifiedFixture() {
  const bytes = 57 * KiB;
  let code = 'const clusterState={nodes:[';
  for (let i = 0; ; i++) {
    const entry = (i ? ',' : '') + JSON.stringify({ id: i, host: `node-${i}`, role: 'be', status: 'a&b<c>d' });
    if (code.length + entry.length + 18 > bytes) break;
    code += entry;
  }
  const end = '"]};';
  code += ',"';
  return '```javascript\n' + code + 'x'.repeat(bytes - code.length - end.length) + end + '\n```\n';
}

export function addWorkload(root, slot) {
  const dir = path.join(root, 'macidea-e2e-workload');
  // Exclusive creation also rejects symlinks or tracked fixture-name collisions in real repositories.
  mkdirSync(dir);
  const tabs = [write(dir, 'controller.go', goFile(0)), write(dir, 'overview.md', `# ${names[slot]}\n\nDeployment summary.\n`),
    write(dir, 'deploy.yaml', manifest(0)), write(dir, 'health.sql', 'SELECT replica, health FROM replicas;\n'),
    write(dir, 'config.json', '{"replicas":3,"policy":"rolling"}\n'), write(dir, 'checks.py', 'def healthy(n):\n    return n > 0\n'),
    write(dir, 'worker.go', goFile(1)), write(dir, 'runbook.md', markdownRunbook(names[slot]))];
  write(dir, 'assets/status.png', Buffer.from('iVBORw0KGgoAAAANSUhEUgAAABgAAAAQCAIAAACDRijCAAAAGklEQVR4nGNQ6SygCmIYNWjUoFGDRg2iDAEAB7GrkEHyAggAAAAASUVORK5CYII=', 'base64'));
  write(dir, 'assets/topology.svg', '<svg xmlns="http://www.w3.org/2000/svg" width="80" height="40"><path d="M0 20h80" stroke="green"/></svg>\n');
  if (slot !== 1) return { tabs };
  const regular = [
    write(dir, 'regular.go', sizedText(100 * KiB, 'package sample\n', '// Deployment capacity for the next rollout.\n', '//')),
    write(dir, 'regular.md', sizedText(100 * KiB, '# Deployment notes\n\n', 'Verify the committed revision and replica health.\n\n')),
    write(dir, 'regular.yaml', sizedText(100 * KiB, 'replicas:\n', '  - role: storage\n    health: ready\n', '#')),
  ];
  const logLine = '2026-01-02T09:00:00Z INFO replica=1042 phase=reconciliation status=ready latency_ms=12\n';
  const burstDirectory = path.join(dir, 'watch-events');
  mkdirSync(burstDirectory);
  return { tabs, regular, burstDirectory,
    fastNative: write(dir, 'fast-native.txt', sizedText(12 * MiB, '', logLine)),
    virtualized: write(dir, 'virtualized.log', sizedText(25 * MiB, '', logLine)),
    minifiedMarkdown: write(dir, 'cluster-state.md', minifiedFixture()),
  };
}

async function syntheticProject(root, slot, signal) {
  mkdirSync(root);
  const workload = addWorkload(root, slot);
  write(root, '.env', 'DEPLOYMENT_STAGE=development\n');
  write(root, '.env.staging', 'DEPLOYMENT_STAGE=staging\n');
  write(root, '.gitignore', '_output/\n*.tmp\n');
  if (slot === 0 || slot === 3) write(root, 'go.mod', `module example.invalid/${names[slot]}\n\ngo 1.21\n`);
  // k8s-sim contains exactly 40,000 working-tree files, including its ten workload and four root files.
  await syntheticSources(slot, root, sourceCounts[slot] - (slot === 0 ? 14 : 0), signal);
  await git(root, ['init', '-q', '-b', 'main'], signal);
  await git(root, ['add', '--all', '--', '.'], signal);
  await git(root, ['commit', '-q', '-m', 'Deterministic benchmark workspace'], signal);
  return workload;
}

function inputRepositories(input) {
  if (!input) return [];
  const root = realpathSync(input);
  const roots = existsSync(path.join(root, '.git')) ? [root] : readdirSync(root, { withFileTypes: true })
    .filter(e => e.isDirectory() && existsSync(path.join(root, e.name, '.git')))
    .map(e => path.join(root, e.name)).sort();
  if (!roots.length) throw new Error(`No Git checkouts found in --repos-dir ${root}`);
  return roots.map(dir => ({ root: dir, name: path.basename(dir), origin: 'input-checkout' }));
}

/** Create five private GUI workspaces. Real inputs are shallow local clones of committed HEAD. */
export async function prepareFixtures(tempRoot, reposDir, signal, coreOnly = false) {
  const base = path.join(realpathSync(tempRoot), 'workspaces');
  const inputs = inputRepositories(reposDir);
  if (inputs.some(({root}) => base === root || base.startsWith(root + path.sep))) {
    throw new Error('The benchmark temporary workspace must be outside every input checkout');
  }
  mkdirSync(base);
  // H-3 measures committed inputs without GUI workload files or uncommitted user edits.
  for (const [i, repo] of inputs.entries()) {
    const copy = path.join(base, 'snapshot-' + i);
    await git(base, ['clone', '--quiet', '--no-local', '--depth', '1', '--no-tags', '--', repo.root, copy], signal);
    repo.root = copy;
    repo.revision = (await git(copy, ['rev-parse', 'HEAD'], signal)).trim();
    repo.origin = 'private-clone';
  }
  if (coreOnly) {
    const syntheticK8s = path.join(base, names[0]);
    await syntheticProject(syntheticK8s, 0, signal);
    const snapshotRepos = [{ name: names[0], root: syntheticK8s, origin: 'synthetic-v1' }, ...inputs];
    return { snapshotRepos, minifiedMarkdown: write(base, 'cluster-state.md', minifiedFixture()),
      projectsMetadata: snapshotRepos.map(({ name, origin, revision }) => ({ role: name, origin, revision })) };
  }
  const assigned = aliases.map(pattern => inputs.find(repo => pattern.test(repo.name)));
  const extras = inputs.filter(repo => !assigned.includes(repo));
  // Fill generic service slots first when fewer than five input checkouts have arbitrary names.
  for (const slot of [3, 4, 2, 1, 0]) if (!assigned[slot]) assigned[slot] = extras.shift();
  const projects = names.map(name => path.join(base, name));
  const workloads = [];
  const projectsMetadata = [];
  for (const [slot, repo] of assigned.entries()) {
    signal?.throwIfAborted();
    const project = projects[slot];
    if (repo) {
      await git(base, ['clone', '--quiet', '--no-local', '--depth', '1', '--no-tags', '--', repo.root, project], signal);
      workloads.push(addWorkload(project, slot));
      projectsMetadata.push({ role: names[slot], origin: 'private-clone', source: repo.name,
        revision: (await git(project, ['rev-parse', 'HEAD'], signal)).trim() });
    } else {
      workloads.push(await syntheticProject(project, slot, signal));
      projectsMetadata.push({ role: names[slot], origin: 'synthetic-v1' });
    }
  }
  let syntheticK8s = projects[0];
  if (assigned[0]) {
    syntheticK8s = path.join(base, 'h3-k8s-sim');
    await syntheticProject(syntheticK8s, 0, signal);
  }
  const tabs = workloads.map(entry => entry.tabs);
  const { regular, fastNative, virtualized, burstDirectory, minifiedMarkdown } = workloads[1];
  return { projects, projectsMetadata, tabs, warmGo: tabs[0][0], warmMarkdown: tabs[0][1], richMarkdown: tabs[1][7],
    previews: tabs.slice(0, 3).map(files => files[7]), regular, fastNative, virtualized, burstDirectory, minifiedMarkdown,
    snapshotRepos: [{ name: names[0], root: syntheticK8s, origin: 'synthetic-v1' }, ...inputs] };
}

/** Time only the production C ABI call. The Python process owns each returned allocation until free_string. */
export async function measureCore(coreLib, fixtures, tempRoot, warmup, iterations, signal) {
  const helper = fileURLToPath(new URL('./bench-multi-project-core.py', import.meta.url));
  const config = { coreLib: realpathSync(coreLib), minifiedMarkdown: fixtures.minifiedMarkdown,
    snapshots: fixtures.snapshotRepos, warmup, iterations };
  const file = write(tempRoot, 'core-benchmark-input.json', JSON.stringify(config));
  const result = await run('python3', ['-I', helper, file], {
    cwd: tempRoot, signal, timeout: (180 + 180 * config.snapshots.length + 3 * (iterations + warmup)) * 1000,
  });
  return JSON.parse(result);
}
