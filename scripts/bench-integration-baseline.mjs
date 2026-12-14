#!/usr/bin/env node

/**
 * MacIDEA Repeatable Integration & System-Resource Benchmark Harness
 *
 * Measures end-to-end integration latency alongside system resource footprints
 * (CPU user+sys ms & %, Physical Footprint & RSS MiB, Disk bundle/cache/IO) across:
 *   1. App bundle & host persistent cache footprint (MacIDEA vs optional Reference IDE)
 *   2. Real & deterministic project tiers (Small / Medium / Large across Go, Rust, Python, + OSS repos)
 *   3. Rust Core integration commands (snapshot, index warm, symbol extraction, search,
 *      Search Everywhere, Git status/historyPage/filtered/diff, index invalidation)
 *   4. Deep Git history (1,000-commit deterministic fixture) paged & filtered queries
 *   5. Large-file virtualized document engine (`macidea_vdoc_*` mmap/memchr/rope)
 *   6. Database sidecar (`macidea-db-sidecar`) SQLite one-shot vs persistent `--serve` NDJSON
 *   7. Swift `-O` FFI ABI v1/v2, Startup Security & Persistent DB/HTTP Sidecar (`--serve`) suite
 *   8. Real isolated MacIDEA.app cold & warm GUI launch (CPU, Physical Footprint, RSS, signposts)
 *   9. Regression comparison mode (`--compare` / `--compare-only`) with configurable thresholds
 *
 * Zero npm dependencies; requires Node.js >= 18 and macOS standard tools (`python3`, `git`, `du`).
 */

import { execFileSync, spawn, spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import {
  closeSync,
  existsSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  openSync,
  readdirSync,
  readFileSync,
  rmSync,
  statSync,
  writeFileSync,
  writeSync,
} from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const SCRIPT_DIR = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(SCRIPT_DIR, "..");
const SCHEMA_VERSION = 1;
const BENCHMARK_NAME = "macidea-integration-resource-baseline";
const LSREGISTER_BIN =
  "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister";

const ACTIVE_CHILDREN = new Set();
const CLEANUP_HOOKS = [];

function registerCleanup(fn) {
  CLEANUP_HOOKS.push(fn);
}

function runAllCleanupsSync() {
  for (const entry of Array.from(ACTIVE_CHILDREN)) {
    try {
      const pid = entry?.child?.pid ?? entry?.pid;
      if (pid) {
        terminateProcessTreeSync(pid, 2000, entry.knownPids, entry.pgid ?? null);
      }
    } catch {
      // Best-effort emergency teardown.
    }
    ACTIVE_CHILDREN.delete(entry);
  }
  while (CLEANUP_HOOKS.length > 0) {
    const hook = CLEANUP_HOOKS.pop();
    try {
      hook();
    } catch {
      // Continue running remaining cleanup hooks.
    }
  }
}

function usage() {
  return `Usage:
  scripts/bench-integration-baseline.mjs [options]

Options:
  --suite multi-project-e2e       Run the five-workspace benchmark (use --suite multi-project-e2e --help)
  --json <path>                  Write structured JSON report to <path>
  --markdown <path>              Write formatted Markdown report to <path>
  --compare <baseline.json>      Compare this run against a prior baseline JSON
  --compare-only <curr> <base>   Compare two saved JSON reports without running benchmarks
  --regression-threshold <pct>   Regression alert threshold in % (default: 15)
  --fail-on-regression           Exit with code 1 when any metric regresses past threshold
  --repos-dir <dir>              Directory of real OSS repos (env: MACIDEA_BENCH_REPOS_DIR)
  --app <path>                   Path to MacIDEA.app bundle (env: MACIDEA_BENCH_APP)
  --core-lib <path>              Path to libmacidea_core.dylib (env: MACIDEA_BENCH_CORE_LIB)
  --build-core                   Build release libmacidea_core.dylib before benchmarking
  --tiers <list>                 Comma-separated tiers: small,medium,large (default: small,medium,large)
  --iterations <n>               Warm query iterations per benchmark (default: 5)
  --git-iterations <n>           Iterations per Git command benchmark (default: 3)
  --large-file-mib <n>           Virtualized large-file fixture size in MiB (default: 24)
  --sample-seconds <n>           Post-ready settle sampling duration for IDE launch (default: 3)
  --skip-swift-ffi               Skip Swift -O FFI ABI v1/v2, Security & DB/HTTP --serve suite
  --skip-ide-launch              Skip launching MacIDEA.app GUI process (headless CI mode)
  --include-reference-ide        Include installed reference IDE comparison (e.g. GoLand.app)
  --reference-ide <path>         Path to reference IDE .app (env: MACIDEA_BENCH_REFERENCE_IDE)
  --allow-reference-ide-launch   Opt-in to launch reference IDE if not already running (bounded teardown)
  -h, --help                     Show this help text
`;
}

function parseArgs(argv) {
  const options = {
    jsonOut: null,
    markdownOut: null,
    comparePath: null,
    compareOnly: null,
    regressionThresholdPct: 15,
    failOnRegression: false,
    reposDir: process.env.MACIDEA_BENCH_REPOS_DIR || null,
    appPath: process.env.MACIDEA_BENCH_APP || null,
    coreLibPath: process.env.MACIDEA_BENCH_CORE_LIB || null,
    buildCore: false,
    tiers: ["small", "medium", "large"],
    iterations: 5,
    gitIterations: 3,
    largeFileMiB: 24,
    sampleSeconds: 3,
    skipSwiftFfi: false,
    skipIdeLaunch: false,
    includeReferenceIde: Boolean(process.env.MACIDEA_BENCH_REFERENCE_IDE),
    referenceIdePath: process.env.MACIDEA_BENCH_REFERENCE_IDE || null,
    allowReferenceIdeLaunch: false,
    help: false,
  };

  function requireValue(flag, index) {
    if (index + 1 >= argv.length) {
      throw new Error(`Missing value for ${flag}`);
    }
    return argv[index + 1];
  }

  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === "-h" || arg === "--help") {
      options.help = true;
    } else if (arg === "--json") {
      options.jsonOut = path.resolve(requireValue(arg, i));
      i += 1;
    } else if (arg === "--markdown") {
      options.markdownOut = path.resolve(requireValue(arg, i));
      i += 1;
    } else if (arg === "--compare") {
      options.comparePath = path.resolve(requireValue(arg, i));
      i += 1;
    } else if (arg === "--compare-only") {
      if (i + 2 >= argv.length) {
        throw new Error("--compare-only requires <current.json> <baseline.json>");
      }
      options.compareOnly = {
        current: path.resolve(argv[i + 1]),
        baseline: path.resolve(argv[i + 2]),
      };
      i += 2;
    } else if (arg === "--regression-threshold") {
      const value = Number(requireValue(arg, i));
      if (!Number.isFinite(value) || value <= 0) {
        throw new Error("--regression-threshold must be a positive number");
      }
      options.regressionThresholdPct = value;
      i += 1;
    } else if (arg === "--fail-on-regression") {
      options.failOnRegression = true;
    } else if (arg === "--repos-dir") {
      options.reposDir = path.resolve(requireValue(arg, i));
      i += 1;
    } else if (arg === "--app") {
      options.appPath = path.resolve(requireValue(arg, i));
      i += 1;
    } else if (arg === "--core-lib") {
      options.coreLibPath = path.resolve(requireValue(arg, i));
      i += 1;
    } else if (arg === "--build-core") {
      options.buildCore = true;
    } else if (arg === "--tiers") {
      const raw = requireValue(arg, i)
        .split(",")
        .map((item) => item.trim().toLowerCase())
        .filter(Boolean);
      const allowed = new Set(["small", "medium", "large"]);
      if (raw.length === 0 || raw.some((item) => !allowed.has(item))) {
        throw new Error("--tiers must be a comma-separated subset of small,medium,large");
      }
      options.tiers = Array.from(new Set(raw));
      i += 1;
    } else if (arg === "--iterations") {
      const value = Number(requireValue(arg, i));
      if (!Number.isInteger(value) || value <= 0) {
        throw new Error("--iterations must be a positive integer");
      }
      options.iterations = value;
      i += 1;
    } else if (arg === "--git-iterations") {
      const value = Number(requireValue(arg, i));
      if (!Number.isInteger(value) || value <= 0) {
        throw new Error("--git-iterations must be a positive integer");
      }
      options.gitIterations = value;
      i += 1;
    } else if (arg === "--large-file-mib") {
      const value = Number(requireValue(arg, i));
      if (!Number.isFinite(value) || value < 1 || value > 2048) {
        throw new Error("--large-file-mib must be between 1 and 2048");
      }
      options.largeFileMiB = value;
      i += 1;
    } else if (arg === "--sample-seconds") {
      const value = Number(requireValue(arg, i));
      if (!Number.isFinite(value) || value <= 0) {
        throw new Error("--sample-seconds must be a positive number");
      }
      options.sampleSeconds = value;
      i += 1;
    } else if (arg === "--skip-swift-ffi") {
      options.skipSwiftFfi = true;
    } else if (arg === "--skip-ide-launch") {
      options.skipIdeLaunch = true;
    } else if (arg === "--include-reference-ide") {
      options.includeReferenceIde = true;
    } else if (arg === "--reference-ide") {
      options.referenceIdePath = path.resolve(requireValue(arg, i));
      options.includeReferenceIde = true;
      i += 1;
    } else if (arg === "--allow-reference-ide-launch") {
      options.allowReferenceIdeLaunch = true;
      options.includeReferenceIde = true;
    } else {
      throw new Error(`Unknown argument: ${arg}`);
    }
  }

  return options;
}

function round(value, digits = 2) {
  if (!Number.isFinite(value)) return null;
  const factor = 10 ** digits;
  return Math.round(value * factor) / factor;
}

function bytesToMiB(bytes, digits = 2) {
  if (!Number.isFinite(bytes)) return null;
  return round(bytes / (1024 * 1024), digits);
}

function kibToMiB(kib, digits = 2) {
  if (!Number.isFinite(kib)) return null;
  return round(kib / 1024, digits);
}

function percentile(values, p) {
  if (!Array.isArray(values) || values.length === 0) return null;
  const sorted = [...values].sort((a, b) => a - b);
  if (sorted.length === 1) return round(sorted[0], 3);
  if (p === 0.5) {
    const mid = Math.floor(sorted.length / 2);
    return round(
      sorted.length % 2 === 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2,
      3,
    );
  }
  const index = Math.min(sorted.length - 1, Math.max(0, Math.ceil(sorted.length * p) - 1));
  return round(sorted[index], 3);
}

function execText(command, args, opts = {}) {
  const res = spawnSync(command, args, {
    encoding: "utf8",
    timeout: opts.timeoutMs ?? 15_000,
    maxBuffer: opts.maxBuffer ?? 32 * 1024 * 1024,
    cwd: opts.cwd,
    env: opts.env,
    input: opts.input,
  });
  if (res.error) {
    if (opts.allowFailure) return null;
    throw res.error;
  }
  if (res.status !== 0) {
    if (opts.allowFailure) return null;
    throw new Error(`${command} ${args.join(" ")} failed (exit ${res.status}): ${(res.stderr || "").trim()}`);
  }
  return (res.stdout || "").trim();
}

function sleepSync(ms) {
  const sab = new SharedArrayBuffer(4);
  const view = new Int32Array(sab);
  Atomics.wait(view, 0, 0, ms);
}

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function isPidAlive(pid) {
  if (!Number.isInteger(pid) || pid <= 0) return false;
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
}

function snapshotProcessTableSync() {
  const raw = execText("/bin/ps", ["-axo", "pid=,ppid=,pgid=,lstart="], {
    allowFailure: true,
    env: { ...process.env, LC_ALL: "C" },
  });
  const table = new Map();
  if (!raw) return table;
  for (const line of raw.split("\n")) {
    const trimmed = line.trim();
    if (!trimmed) continue;
    const match = trimmed.match(/^(\d+)\s+(\d+)\s+(\d+)\s+(.+)$/);
    if (!match) continue;
    const pid = Number(match[1]);
    const ppid = Number(match[2]);
    const procPgid = Number(match[3]);
    const startKey = match[4].trim();
    if (!Number.isInteger(pid) || !Number.isInteger(ppid) || !Number.isInteger(procPgid)) continue;
    table.set(pid, { pid, ppid, pgid: procPgid, startKey });
  }
  return table;
}

/**
 * Discovers live processes owned by `rootPid` (descendants, process-group members,
 * and previously observed PIDs whose start timestamp still matches). Any previously
 * tracked PID that exited or whose PID was reused with a different start timestamp
 * is pruned from `knownPids` and never signaled.
 */
function listRelatedPidsSync(rootPid, pgid = null, knownPids = null) {
  const table = snapshotProcessTableSync();
  const tracked = knownPids instanceof Map ? knownPids : new Map();

  const childrenByParent = new Map();
  for (const proc of table.values()) {
    if (!childrenByParent.has(proc.ppid)) childrenByParent.set(proc.ppid, []);
    childrenByParent.get(proc.ppid).push(proc.pid);
  }

  // Verify every previously recorded PID against its captured start timestamp.
  const verifiedSeeds = new Set();
  for (const [pid, expectedStart] of Array.from(tracked.entries())) {
    const live = table.get(pid);
    if (!live) {
      tracked.delete(pid);
      continue;
    }
    if (expectedStart === null) {
      tracked.set(pid, live.startKey);
      verifiedSeeds.add(pid);
    } else if (live.startKey === expectedStart) {
      verifiedSeeds.add(pid);
    } else {
      // PID was reused by an unrelated process; drop it immediately.
      tracked.delete(pid);
    }
  }

  const rootLive = table.get(rootPid);
  if (rootLive) {
    const rootExpected = tracked.get(rootPid);
    if (rootExpected === undefined || rootExpected === null || rootExpected === rootLive.startKey) {
      tracked.set(rootPid, rootLive.startKey);
      verifiedSeeds.add(rootPid);
    }
  }

  // Add process-group members only if pgid matches a spawned detached group leader.
  if (Number.isInteger(pgid) && pgid > 0) {
    const rootStart = tracked.get(rootPid) ?? null;
    for (const proc of table.values()) {
      if (proc.pgid !== pgid) continue;
      const recorded = tracked.get(proc.pid);
      if (recorded !== undefined && recorded !== null && recorded !== proc.startKey) {
        continue;
      }
      // If root is alive (or pgid still contains verified members), record group member.
      if (rootLive || verifiedSeeds.size > 0 || rootStart !== null) {
        tracked.set(proc.pid, proc.startKey);
        verifiedSeeds.add(proc.pid);
      }
    }
  }

  const related = new Set(verifiedSeeds);
  const queue = Array.from(related);
  while (queue.length > 0) {
    const current = queue.shift();
    for (const childPid of childrenByParent.get(current) || []) {
      const childProc = table.get(childPid);
      if (!childProc || related.has(childPid)) continue;
      const recorded = tracked.get(childPid);
      if (recorded !== undefined && recorded !== null && recorded !== childProc.startKey) {
        continue;
      }
      tracked.set(childPid, childProc.startKey);
      related.add(childPid);
      queue.push(childPid);
    }
  }
  return Array.from(related);
}

function captureInitialPidMap(rootPid) {
  const map = new Map();
  if (!Number.isInteger(rootPid) || rootPid <= 0) return map;
  const table = snapshotProcessTableSync();
  const entry = table.get(rootPid);
  map.set(rootPid, entry ? entry.startKey : null);
  return map;
}

function mergeObservedProcesses(knownPids, observedProcesses) {
  if (!(knownPids instanceof Map) || !Array.isArray(observedProcesses)) return;
  for (const item of observedProcesses) {
    const pid = item?.pid;
    const startKey = item?.startKey;
    if (!Number.isInteger(pid) || pid <= 0 || typeof startKey !== "string" || !startKey) continue;
    if (!knownPids.has(pid)) {
      knownPids.set(pid, startKey);
    }
  }
}

function signalVerifiedPids(pids, knownPids, pgid, signal) {
  // Re-verify process start-time identity immediately before signaling to prevent PID-reuse kills.
  const table = snapshotProcessTableSync();
  const verified = [];
  let hasVerifiedGroupMember = false;
  for (const pid of pids) {
    const live = table.get(pid);
    if (!live) continue;
    const expected = knownPids instanceof Map ? knownPids.get(pid) : null;
    if (expected && live.startKey !== expected) continue;
    verified.push(pid);
    if (Number.isInteger(pgid) && pgid > 0 && live.pgid === pgid) {
      hasVerifiedGroupMember = true;
    }
  }
  for (const pid of [...verified].reverse()) {
    try {
      process.kill(pid, signal);
    } catch {
      // Ignore already-exited PIDs.
    }
  }
  if (hasVerifiedGroupMember) {
    try {
      process.kill(-pgid, signal);
    } catch {
      // Process group already empty.
    }
  }
}

function terminateProcessTreeSync(rootPid, graceMs = 3000, knownPids = null, pgid = null) {
  const tracked = knownPids instanceof Map ? knownPids : captureInitialPidMap(rootPid);
  const collectAlive = () =>
    listRelatedPidsSync(rootPid, pgid, tracked).filter(isPidAlive);

  let alive = collectAlive();
  if (alive.length === 0) return true;
  signalVerifiedPids(alive, tracked, pgid, "SIGTERM");

  const deadline = Date.now() + graceMs;
  while (Date.now() < deadline) {
    alive = collectAlive();
    if (alive.length === 0) return true;
    sleepSync(100);
  }

  alive = collectAlive();
  if (alive.length > 0) {
    signalVerifiedPids(alive, tracked, pgid, "SIGKILL");
  }
  const hardDeadline = Date.now() + 1500;
  while (Date.now() < hardDeadline) {
    alive = collectAlive();
    if (alive.length === 0) return true;
    sleepSync(50);
  }
  return collectAlive().length === 0;
}

/**
 * Asynchronous process-tree termination that yields to Node's event loop so
 * libuv can reap direct children immediately upon SIGCHLD, while verifying
 * process start-time identity before signaling any tracked PID or group.
 */
async function terminateProcessTreeAsync(child, graceMs = 4000, knownPids = null, pgid = null) {
  const rootPid = child?.pid;
  if (!rootPid) return true;
  const tracked = knownPids instanceof Map ? knownPids : captureInitialPidMap(rootPid);
  const childExited = () => child.exitCode !== null || child.signalCode !== null;

  const collectAlive = () => {
    const related = listRelatedPidsSync(rootPid, pgid, tracked);
    return related.filter((p) => {
      if (p === rootPid) return !childExited() && isPidAlive(rootPid);
      return isPidAlive(p);
    });
  };

  let alive = collectAlive();
  if (alive.length === 0) return true;
  signalVerifiedPids(alive, tracked, pgid, "SIGTERM");

  const deadline = Date.now() + graceMs;
  while (Date.now() < deadline) {
    alive = collectAlive();
    if (alive.length === 0) return true;
    await sleep(50);
  }

  alive = collectAlive();
  if (alive.length > 0) {
    signalVerifiedPids(alive, tracked, pgid, "SIGKILL");
  }
  const hardDeadline = Date.now() + 2000;
  while (Date.now() < hardDeadline) {
    alive = collectAlive();
    if (alive.length === 0) return true;
    await sleep(50);
  }
  return collectAlive().length === 0;
}

function duKiB(targetPath) {
  if (!targetPath || !existsSync(targetPath)) return null;
  const out = execText("/usr/bin/du", ["-sk", targetPath], { allowFailure: true, timeoutMs: 30_000 });
  if (!out) return null;
  const first = Number(out.split(/\s+/)[0]);
  return Number.isFinite(first) ? first : null;
}

function readPlistJson(plistPath) {
  if (!plistPath || !existsSync(plistPath)) return null;
  const raw = execText("/usr/bin/plutil", ["-convert", "json", "-o", "-", plistPath], {
    allowFailure: true,
  });
  if (!raw) return null;
  try {
    return JSON.parse(raw);
  } catch {
    return null;
  }
}

function resolveRepoContext() {
  const gitCommonDir = execText("git", ["-C", REPO_ROOT, "rev-parse", "--git-common-dir"], {
    allowFailure: true,
  });
  let gitCommonRoot = REPO_ROOT;
  if (gitCommonDir) {
    const resolvedCommon = path.resolve(REPO_ROOT, gitCommonDir);
    if (path.basename(resolvedCommon) === ".git") {
      gitCommonRoot = path.dirname(resolvedCommon);
    }
  }
  const headSha = execText("git", ["-C", REPO_ROOT, "rev-parse", "HEAD"], { allowFailure: true });
  const headShort = headSha ? headSha.slice(0, 8) : null;
  const branch = execText("git", ["-C", REPO_ROOT, "rev-parse", "--abbrev-ref", "HEAD"], {
    allowFailure: true,
  });
  const dirtyOut = execText("git", ["-C", REPO_ROOT, "status", "--porcelain"], { allowFailure: true });
  return {
    repoRoot: REPO_ROOT,
    gitCommonRoot,
    headSha,
    headShort,
    branch,
    isDirty: Boolean(dirtyOut && dirtyOut.length > 0),
  };
}

function rustHostTriple() {
  const arch = os.arch();
  if (arch === "arm64") return "aarch64-apple-darwin";
  if (arch === "x64") return "x86_64-apple-darwin";
  return `${arch}-apple-darwin`;
}

function latestRustCoreSourceTimestampMs(repoRoot) {
  const rustPaths = ["rust/Cargo.toml", "rust/Cargo.lock", "rust/macidea-core", "rust/macidea-git-host"];
  // Use the latest git commit touching Rust Core sources so clean worktree checkouts
  // don't appear spuriously newer than an already-current Release dylib.
  const commitTsStr = execText(
    "git",
    ["-C", repoRoot, "log", "-1", "--format=%ct", "--", ...rustPaths],
    { allowFailure: true },
  );
  let latestMs = commitTsStr && /^\d+$/.test(commitTsStr) ? Number(commitTsStr) * 1000 : 0;

  // If any Rust Core file has uncommitted edits, also factor in its filesystem mtime.
  const dirtyRust = execText(
    "git",
    ["-C", repoRoot, "status", "--porcelain", "--", ...rustPaths],
    { allowFailure: true },
  );
  if (dirtyRust) {
    for (const line of dirtyRust.split("\n")) {
      if (!line.trim()) continue;
      const rel = line.slice(3).trim().replace(/^.* -> /, "");
      const full = path.join(repoRoot, rel);
      try {
        const mtimeMs = statSync(full).mtimeMs;
        if (mtimeMs > latestMs) latestMs = mtimeMs;
      } catch {
        // Deleted or unreadable path; conservatively force rebuild.
        return Date.now();
      }
    }
  }
  return latestMs;
}

function sha256ShortFile(filePath) {
  try {
    const hash = createHash("sha256");
    hash.update(readFileSync(filePath));
    return hash.digest("hex").slice(0, 12);
  } catch {
    return null;
  }
}

function resolveCoreLib(options, repoContext) {
  if (options.coreLibPath) {
    if (!existsSync(options.coreLibPath)) {
      throw new Error(`Specified --core-lib does not exist: ${options.coreLibPath}`);
    }
    return options.coreLibPath;
  }
  const triple = rustHostTriple();
  const customTargetDir = process.env.MACIDEA_RUST_TARGET_DIR || null;
  const searchRoots = Array.from(new Set([repoContext.repoRoot, repoContext.gitCommonRoot]));
  const candidates = [];
  if (customTargetDir) {
    candidates.push(
      path.join(customTargetDir, triple, "release/libmacidea_core.dylib"),
      path.join(customTargetDir, "release/libmacidea_core.dylib"),
    );
  }
  for (const root of searchRoots) {
    candidates.push(
      path.join(root, "rust/target/macos", triple, "release/libmacidea_core.dylib"),
      path.join(root, "rust/target/macos/release/libmacidea_core.dylib"),
      path.join(root, "rust/target", triple, "release/libmacidea_core.dylib"),
      path.join(root, "rust/target/release/libmacidea_core.dylib"),
    );
  }
  const latestSourceMs = latestRustCoreSourceTimestampMs(repoContext.repoRoot);
  if (!options.buildCore) {
    for (const candidate of candidates) {
      if (!existsSync(candidate)) continue;
      const dylibMtimeMs = statSync(candidate).mtimeMs;
      if (latestSourceMs > 0 && dylibMtimeMs < latestSourceMs) {
        console.error(
          `[bench] Skipping stale libmacidea_core.dylib (${path.basename(candidate)}, built ${new Date(dylibMtimeMs).toISOString()} < Rust Core source ${new Date(latestSourceMs).toISOString()})`,
        );
        continue;
      }
      return candidate;
    }
  }
  const buildScript = path.join(repoContext.repoRoot, "scripts/build-rust-core.sh");
  if (!existsSync(buildScript)) {
    throw new Error("Could not locate a current libmacidea_core.dylib and scripts/build-rust-core.sh is missing.");
  }
  console.error(`[bench] Building fresh release libmacidea_core.dylib for ${triple}...`);
  execFileSync("/bin/zsh", [buildScript, "--release", "--target", triple], {
    cwd: repoContext.repoRoot,
    stdio: "inherit",
    timeout: 600_000,
  });
  const effectiveTargetDir = customTargetDir || path.join(repoContext.repoRoot, "rust/target/macos");
  const built = path.join(effectiveTargetDir, triple, "release/libmacidea_core.dylib");
  if (!existsSync(built)) {
    throw new Error(`Release build completed but dylib not found at ${built}`);
  }
  return built;
}

function resolveAppBundle(options, repoContext) {
  if (options.appPath) {
    return existsSync(options.appPath) ? options.appPath : null;
  }
  const distDir = path.join(repoContext.repoRoot, "dist");
  if (existsSync(distDir)) {
    const distApps = readdirSync(distDir)
      .filter((name) => name.startsWith("MacIDEA") && name.endsWith(".app"))
      .map((name) => {
        const full = path.join(distDir, name);
        return { full, mtimeMs: statSync(full).mtimeMs };
      })
      .sort((a, b) => b.mtimeMs - a.mtimeMs);
    if (distApps.length > 0) return distApps[0].full;
  }
  for (const candidate of [
    "/Applications/MacIDEA.app",
    path.join(os.homedir(), "Applications/MacIDEA.app"),
  ]) {
    if (existsSync(candidate)) return candidate;
  }
  return null;
}

function resolveReposDir(options, repoContext) {
  if (options.reposDir) {
    return existsSync(options.reposDir) ? options.reposDir : null;
  }
  const searchRoots = Array.from(new Set([repoContext.repoRoot, repoContext.gitCommonRoot]));
  const discovered = [];
  for (const root of searchRoots) {
    const artifactsDir = path.join(root, ".artifacts");
    if (!existsSync(artifactsDir)) continue;
    let entries = [];
    try {
      entries = readdirSync(artifactsDir);
    } catch {
      continue;
    }
    for (const entry of entries) {
      if (!entry.startsWith("parity-")) continue;
      const candidate = path.join(artifactsDir, entry, "repos");
      if (existsSync(candidate) && statSync(candidate).isDirectory()) {
        discovered.push({ name: entry, dir: candidate });
      }
    }
  }
  discovered.sort((a, b) => b.name.localeCompare(a.name));
  return discovered.length > 0 ? discovered[0].dir : null;
}

function resolveReferenceIde(options) {
  if (!options.includeReferenceIde) return null;
  if (options.referenceIdePath) {
    return existsSync(options.referenceIdePath) ? options.referenceIdePath : null;
  }
  for (const candidate of [
    path.join(os.homedir(), "Applications/GoLand.app"),
    "/Applications/GoLand.app",
  ]) {
    if (existsSync(candidate)) return candidate;
  }
  return null;
}

function resolveDbSidecar(appPath, repoContext) {
  const candidates = [];
  if (appPath) {
    candidates.push(path.join(appPath, "Contents/Helpers/macidea-db-sidecar"));
  }
  const triple = rustHostTriple();
  const customTargetDir = process.env.MACIDEA_RUST_TARGET_DIR || null;
  if (customTargetDir) {
    candidates.push(
      path.join(customTargetDir, triple, "release/macidea-db-sidecar"),
      path.join(customTargetDir, "release/macidea-db-sidecar"),
      path.join(customTargetDir, "debug/macidea-db-sidecar"),
    );
  }
  for (const root of Array.from(new Set([repoContext.repoRoot, repoContext.gitCommonRoot]))) {
    candidates.push(
      path.join(root, "rust/target/macos", triple, "release/macidea-db-sidecar"),
      path.join(root, "rust/target/release/macidea-db-sidecar"),
      path.join(root, "rust/target/debug/macidea-db-sidecar"),
    );
  }
  for (const candidate of candidates) {
    if (existsSync(candidate)) return candidate;
  }
  return null;
}

function resolveHttpSidecar(appPath, repoContext) {
  const candidates = [];
  if (appPath) {
    candidates.push(
      path.join(
        appPath,
        "Contents/Resources/OfficialPlugins/dev.macidea.plugin.http-client/bin/macidea-http-sidecar",
      ),
    );
  }
  const triple = rustHostTriple();
  const customTargetDir = process.env.MACIDEA_RUST_TARGET_DIR || null;
  if (customTargetDir) {
    candidates.push(
      path.join(customTargetDir, triple, "release/macidea-http-sidecar"),
      path.join(customTargetDir, "release/macidea-http-sidecar"),
      path.join(customTargetDir, "debug/macidea-http-sidecar"),
    );
  }
  for (const root of Array.from(new Set([repoContext.repoRoot, repoContext.gitCommonRoot]))) {
    candidates.push(
      path.join(root, "rust/target/macos", triple, "release/macidea-http-sidecar"),
      path.join(root, "rust/target", triple, "release/macidea-http-sidecar"),
      path.join(root, "rust/target/release/macidea-http-sidecar"),
      path.join(root, "rust/target/debug/macidea-http-sidecar"),
    );
  }
  for (const candidate of candidates) {
    if (existsSync(candidate)) return candidate;
  }
  return null;
}

function stripSwiftFfiSamples(node) {
  if (Array.isArray(node)) {
    return node.map(stripSwiftFfiSamples);
  }
  if (node && typeof node === "object") {
    const out = {};
    for (const [k, v] of Object.entries(node)) {
      if (k === "samples_ms") continue;
      out[k] = stripSwiftFfiSamples(v);
    }
    return out;
  }
  return node;
}

async function runSwiftFfiBenchmark({
  repoContext,
  appPath,
  dbSidecarPath,
  httpSidecarPath,
  explicitCoreLibPath,
  tempDir,
  timeoutMs = 240_000,
}) {
  const scriptPath = path.join(repoContext.repoRoot, "scripts/bench-ffi-swift.sh");
  if (!existsSync(scriptPath)) {
    return { skipped: true, reason: "scripts/bench-ffi-swift.sh not found" };
  }
  const outPath = path.join(tempDir, "swift-ffi-bench.json");
  const args = [scriptPath, outPath];
  if (appPath && existsSync(appPath)) {
    args.push("--app", appPath);
  }
  // When --core-lib is explicitly pinned, match its exact sibling static archive
  // rather than silently measuring a different or stale archive.
  if (explicitCoreLibPath) {
    const siblingArchive = path.join(path.dirname(explicitCoreLibPath), "libmacidea_core.a");
    if (!existsSync(siblingArchive)) {
      return {
        skipped: true,
        reason: `--core-lib pinned to ${explicitCoreLibPath} without sibling libmacidea_core.a`,
      };
    }
    args.push("--rust-archive", siblingArchive, "--no-build-core");
  } else if (process.env.MACIDEA_BENCH_SKIP_BUILD_CORE === "1") {
    args.push("--no-build-core");
  }
  const env = { ...process.env };
  if (dbSidecarPath) env.MACIDEA_DB_SIDECAR = dbSidecarPath;
  if (httpSidecarPath) env.MACIDEA_HTTP_SIDECAR = httpSidecarPath;

  const child = spawn("/bin/zsh", args, {
    cwd: repoContext.repoRoot,
    env,
    detached: true,
    stdio: ["ignore", "pipe", "pipe"],
  });
  const knownPids = captureInitialPidMap(child.pid);
  const childEntry = { child, knownPids, pgid: child.pid ?? null };
  ACTIVE_CHILDREN.add(childEntry);

  const stdoutChunks = [];
  const stderrChunks = [];
  let timedOut = false;
  child.stdout.on("data", (chunk) => stdoutChunks.push(chunk));
  child.stderr.on("data", (chunk) => stderrChunks.push(chunk));

  let timer = null;
  try {
    const exitResult = await new Promise((resolve, reject) => {
      timer = setTimeout(() => {
        timedOut = true;
        resolve({ code: null, signal: "TIMEOUT" });
      }, timeoutMs);
      child.once("error", reject);
      child.once("close", (code, signal) => resolve({ code, signal }));
    });

    if (timedOut) {
      if (child.pid) {
        await terminateProcessTreeAsync(child, 3000, knownPids, child.pid);
      }
      throw new Error(`bench-ffi-swift.sh timed out after ${timeoutMs}ms`);
    }

    if (child.pid) {
      await terminateProcessTreeAsync(child, 1000, knownPids, child.pid);
    }

    if (exitResult.code !== 0 || !existsSync(outPath)) {
      const stderrText = Buffer.concat(stderrChunks).toString("utf8");
      const stdoutText = Buffer.concat(stdoutChunks).toString("utf8");
      const detail = (stderrText || stdoutText).trim().split("\n").slice(-6).join(" | ");
      throw new Error(`bench-ffi-swift.sh failed (exit=${exitResult.code}, signal=${exitResult.signal}): ${detail}`);
    }
    return stripSwiftFfiSamples(JSON.parse(readFileSync(outPath, "utf8")));
  } catch (err) {
    if (child.pid) {
      await terminateProcessTreeAsync(child, 3000, knownPids, child.pid);
    }
    throw err;
  } finally {
    if (timer) clearTimeout(timer);
    ACTIVE_CHILDREN.delete(childEntry);
  }
}

function collectHostFingerprint(repoContext, appPath, coreLibPath) {
  const cpuBrand = execText("/usr/sbin/sysctl", ["-n", "machdep.cpu.brand_string"], { allowFailure: true });
  const cpuCores = Number(execText("/usr/sbin/sysctl", ["-n", "hw.ncpu"], { allowFailure: true })) || os.cpus().length;
  const memBytes = Number(execText("/usr/sbin/sysctl", ["-n", "hw.memsize"], { allowFailure: true })) || os.totalmem();
  const osProduct = execText("/usr/bin/sw_vers", ["-productName"], { allowFailure: true }) || "macOS";
  const osVersion = execText("/usr/bin/sw_vers", ["-productVersion"], { allowFailure: true }) || os.release();
  const osBuild = execText("/usr/bin/sw_vers", ["-buildVersion"], { allowFailure: true }) || "unknown";
  const gitVersion = execText("git", ["--version"], { allowFailure: true });
  const pythonVersion = execText("/usr/bin/python3", ["--version"], { allowFailure: true });
  const rustcVersion = execText("rustc", ["--version"], { allowFailure: true });

  const appPlist = appPath ? readPlistJson(path.join(appPath, "Contents/Info.plist")) : null;

  return {
    recordedAtUtc: new Date().toISOString(),
    hardware: {
      cpuBrand: cpuBrand || "unknown",
      logicalCores: cpuCores,
      memoryGiB: round(memBytes / (1024 ** 3), 2),
      arch: os.arch(),
    },
    os: {
      productName: osProduct,
      productVersion: osVersion,
      buildVersion: osBuild,
    },
    toolchain: {
      nodeVersion: process.version,
      pythonVersion: pythonVersion || "unknown",
      gitVersion: gitVersion || "unknown",
      rustcVersion: rustcVersion || "not-installed",
    },
    repository: {
      headSha: repoContext.headSha,
      headShort: repoContext.headShort,
      branch: repoContext.branch,
      isDirty: repoContext.isDirty,
    },
    macideaApp: appPlist
      ? {
          pathDisplay: appPath.startsWith(os.homedir())
            ? appPath.replace(os.homedir(), "~")
            : appPath,
          version: appPlist.CFBundleShortVersionString || null,
          build: appPlist.CFBundleVersion || null,
          releaseDate: appPlist.MacIDEAReleaseDate || null,
          buildGitRevision: appPlist.MacIDEABuildGitRevision || null,
          buildGitDirty: appPlist.MacIDEABuildGitDirty ?? null,
          buildTimestamp: appPlist.MacIDEABuildTimestamp || null,
        }
      : null,
    coreLibDisplay: coreLibPath
      ? path.relative(repoContext.gitCommonRoot, coreLibPath).startsWith("..")
        ? path.basename(coreLibPath)
        : path.relative(repoContext.gitCommonRoot, coreLibPath)
      : null,
    coreLibSha256Short: coreLibPath && existsSync(coreLibPath) ? sha256ShortFile(coreLibPath) : null,
    loadAvgStart: os.loadavg().map((v) => round(v, 2)),
  };
}

function measureAppAndDiskFootprint(appPath, coreLibPath, refIdePath, repoContext) {
  const result = {
    macidea: null,
    referenceIde: null,
    ratios: {},
    hostPersistentStorage: {
      macidea: {},
      referenceIde: null,
    },
  };

  if (appPath && existsSync(appPath)) {
    const totalKiB = duKiB(appPath);
    const mainBinPath = path.join(appPath, "Contents/MacOS/MacIDEA");
    const mainBinBytes = existsSync(mainBinPath) ? statSync(mainBinPath).size : null;
    const mainBinKiB = duKiB(mainBinPath);

    const helpersDir = path.join(appPath, "Contents/Helpers");
    const helpers = [];
    if (existsSync(helpersDir)) {
      for (const name of readdirSync(helpersDir).sort()) {
        const full = path.join(helpersDir, name);
        const st = lstatSync(full);
        helpers.push({
          name,
          diskMiB: kibToMiB(duKiB(full), 3),
          apparentMiB: st.isFile() ? bytesToMiB(st.size, 3) : null,
        });
      }
    }

    const frameworksDir = path.join(appPath, "Contents/Frameworks");
    const frameworks = [];
    if (existsSync(frameworksDir)) {
      for (const name of readdirSync(frameworksDir).sort()) {
        const full = path.join(frameworksDir, name);
        frameworks.push({
          name,
          diskMiB: kibToMiB(duKiB(full), 3),
        });
      }
    }

    const pluginsDir = path.join(appPath, "Contents/Resources/OfficialPlugins");
    const plugins = [];
    let totalPluginsKiB = 0;
    let nativeCount = 0;
    let languagePackCount = 0;
    let declarativeCount = 0;
    if (existsSync(pluginsDir)) {
      for (const dirName of readdirSync(pluginsDir).sort()) {
        const full = path.join(pluginsDir, dirName);
        if (!statSync(full).isDirectory()) continue;
        const sizeKiB = duKiB(full) ?? 0;
        totalPluginsKiB += sizeKiB;
        const manifestPath = path.join(full, "plugin.json");
        let manifest = null;
        if (existsSync(manifestPath)) {
          try {
            manifest = JSON.parse(readFileSync(manifestPath, "utf8"));
          } catch {
            manifest = null;
          }
        }
        const entries = readdirSync(full);
        const hasNativeBundle = entries.some((e) => e.endsWith(".bundle"));
        const sidecarBinDir = path.join(full, "bin");
        const sidecars = [];
        if (existsSync(sidecarBinDir) && statSync(sidecarBinDir).isDirectory()) {
          for (const binName of readdirSync(sidecarBinDir).sort()) {
            const binFull = path.join(sidecarBinDir, binName);
            sidecars.push({
              name: binName,
              diskMiB: kibToMiB(duKiB(binFull), 3),
              apparentMiB: bytesToMiB(statSync(binFull).size, 3),
            });
          }
        }
        let kind = "declarative-syntax";
        if (
          manifest?.languagePack ||
          manifest?.metadata?.category === "language-pack" ||
          manifest?.category === "language-pack"
        ) {
          kind = "language-pack";
          languagePackCount += 1;
        } else if (hasNativeBundle) {
          kind = "native-bundle";
          nativeCount += 1;
        } else {
          declarativeCount += 1;
        }
        plugins.push({
          id: manifest?.id || dirName,
          kind,
          diskKiB: sizeKiB,
          diskMiB: kibToMiB(sizeKiB, 3),
          sidecars,
        });
      }
    }

    let coreLibInfo = null;
    if (coreLibPath && existsSync(coreLibPath)) {
      const staticLibPath = coreLibPath.replace(/\.dylib$/, ".a");
      coreLibInfo = {
        dylibMiB: bytesToMiB(statSync(coreLibPath).size, 3),
        staticLibMiB: existsSync(staticLibPath) ? bytesToMiB(statSync(staticLibPath).size, 3) : null,
      };
    }

    result.macidea = {
      totalDiskKiB: totalKiB,
      totalDiskMiB: kibToMiB(totalKiB, 2),
      mainBinaryDiskMiB: kibToMiB(mainBinKiB, 2),
      mainBinaryApparentMiB: bytesToMiB(mainBinBytes, 2),
      rustCoreLibrary: coreLibInfo,
      helpers,
      helpersTotalDiskMiB: round(helpers.reduce((sum, h) => sum + (h.diskMiB || 0), 0), 2),
      frameworks,
      officialPlugins: {
        totalCount: plugins.length,
        nativeCount,
        languagePackCount,
        declarativeSyntaxCount: declarativeCount,
        totalDiskKiB: totalPluginsKiB,
        totalDiskMiB: kibToMiB(totalPluginsKiB, 2),
        items: plugins,
      },
    };
  }

  // Host persistent storage for MacIDEA (Application Support, Caches, and Logs).
  const home = os.homedir();
  const macideaSupportDir = path.join(home, "Library/Application Support/MacIDEA");
  const macideaCachesDir = path.join(home, "Library/Caches/MacIDEA");
  const macideaLogsDir = path.join(home, "Library/Logs/MacIDEA");
  const macideaSupportKiB = duKiB(macideaSupportDir) ?? 0;
  const macideaCachesKiB = duKiB(macideaCachesDir) ?? 0;
  const macideaLogsKiB = duKiB(macideaLogsDir) ?? 0;
  result.hostPersistentStorage.macidea = {
    applicationSupportKiB: macideaSupportKiB,
    applicationSupportMiB: kibToMiB(macideaSupportKiB, 3),
    cachesKiB: macideaCachesKiB,
    cachesMiB: kibToMiB(macideaCachesKiB, 3),
    logsKiB: macideaLogsKiB,
    logsMiB: kibToMiB(macideaLogsKiB, 3),
    supportAndLogsMiB: kibToMiB(macideaSupportKiB + macideaLogsKiB, 3),
    totalDiskMiB: kibToMiB(macideaSupportKiB + macideaCachesKiB + macideaLogsKiB, 3),
    note: "MacIDEA keeps workspace trigram/symbol search indexes purely in memory (0 B workspace cache on disk); persistent disk usage covers on-demand LocalHistory, logs, and optional LSP caches.",
  };

  if (refIdePath && existsSync(refIdePath)) {
    const plist = readPlistJson(path.join(refIdePath, "Contents/Info.plist")) || {};
    const totalKiB = duKiB(refIdePath);
    const execName = plist.CFBundleExecutable || "goland";
    const mainBinPath = path.join(refIdePath, "Contents/MacOS", execName);
    const jbrKiB = duKiB(path.join(refIdePath, "Contents/jbr"));
    const pluginsKiB = duKiB(path.join(refIdePath, "Contents/plugins"));
    const libKiB = duKiB(path.join(refIdePath, "Contents/lib"));

    result.referenceIde = {
      name: plist.CFBundleName || path.basename(refIdePath, ".app"),
      version: plist.CFBundleShortVersionString || null,
      build: plist.CFBundleVersion || null,
      executableName: execName,
      pathDisplay: refIdePath.startsWith(home) ? refIdePath.replace(home, "~") : refIdePath,
      totalDiskKiB: totalKiB,
      totalDiskMiB: kibToMiB(totalKiB, 2),
      mainBinaryDiskMiB: kibToMiB(duKiB(mainBinPath), 2),
      jbrDiskMiB: kibToMiB(jbrKiB, 2),
      pluginsDiskMiB: kibToMiB(pluginsKiB, 2),
      libDiskMiB: kibToMiB(libKiB, 2),
    };

    if (result.macidea?.totalDiskMiB && result.referenceIde?.totalDiskMiB) {
      result.ratios.bundleDiskRatioRefOverMacIDEA = round(
        result.referenceIde.totalDiskMiB / result.macidea.totalDiskMiB,
        2,
      );
    }

    // Measure JetBrains caches/support matching product name prefix (e.g. GoLand*).
    const productPrefix = (result.referenceIde.name || "GoLand").replace(/\s+/g, "");
    const jbCacheBase = path.join(home, "Library/Caches/JetBrains");
    const jbSupportBase = path.join(home, "Library/Application Support/JetBrains");
    let refCacheKiB = 0;
    let refSupportKiB = 0;
    const matchedDirs = [];
    for (const [kind, baseDir] of [
      ["caches", jbCacheBase],
      ["applicationSupport", jbSupportBase],
    ]) {
      if (!existsSync(baseDir)) continue;
      for (const entry of readdirSync(baseDir)) {
        if (entry.toLowerCase().startsWith(productPrefix.toLowerCase())) {
          const full = path.join(baseDir, entry);
          const sz = duKiB(full) ?? 0;
          if (kind === "caches") refCacheKiB += sz;
          else refSupportKiB += sz;
          matchedDirs.push({ kind, name: entry, diskMiB: kibToMiB(sz, 2) });
        }
      }
    }
    result.hostPersistentStorage.referenceIde = {
      productPrefix,
      cachesDiskMiB: kibToMiB(refCacheKiB, 2),
      applicationSupportDiskMiB: kibToMiB(refSupportKiB, 2),
      totalDiskMiB: kibToMiB(refCacheKiB + refSupportKiB, 2),
      directories: matchedDirs,
    };
  }

  return result;
}

// ============================================================================
// Deterministic Project Fixture Generator (Go / Rust / Python + Deep Git 1000)
// ============================================================================

function pad2(n) {
  return String(n).padStart(2, "0");
}

function generateGoFileContent(pkgIndex, fileIndex, isTest) {
  const pkgName = `pkg${pad2(pkgIndex)}`;
  const typeName = `OrderEngine${pad2(pkgIndex)}Unit${pad2(fileIndex)}`;
  const methodName = `ProcessBatch${pad2(pkgIndex)}Step${pad2(fileIndex)}`;
  if (isTest) {
    return `package ${pkgName}

import "testing"

func Test${typeName}Execute(t *testing.T) {
\tengine := New${typeName}("bench-node-${pkgIndex}-${fileIndex}")
\tgot, err := engine.${methodName}(42, "macidea_bench_needle_${pkgIndex}")
\tif err != nil {
\t\tt.Fatalf("unexpected error: %v", err)
\t}
\tif got.ProcessedCount != 42 {
\t\tt.Fatalf("expected 42, got %d", got.ProcessedCount)
\t}
}
`;
  }
  const lines = [
    `package ${pkgName}`,
    ``,
    `import (`,
    `\t"errors"`,
    `\t"fmt"`,
    `\t"strings"`,
    `)`,
    ``,
    `// ${typeName} coordinates deterministic workload batches for integration benchmarking.`,
    `type ${typeName} struct {`,
    `\tNodeID string`,
    `\tRegion string`,
    `\tRetryBudget int`,
    `\tMetricsBucket string`,
    `}`,
    ``,
    `// ${typeName}Result captures processed items and diagnostic tags.`,
    `type ${typeName}Result struct {`,
    `\tProcessedCount int`,
    `\tChecksum uint64`,
    `\tSummary string`,
    `}`,
    ``,
    `// New${typeName} constructs a configured engine instance.`,
    `func New${typeName}(nodeID string) *${typeName} {`,
    `\treturn &${typeName}{`,
    `\t\tNodeID: nodeID,`,
    `\t\tRegion: "us-west-${pkgIndex % 4}",`,
    `\t\tRetryBudget: ${(fileIndex % 5) + 1},`,
    `\t\tMetricsBucket: "macidea_bench_metrics_${pkgName}",`,
    `\t}`,
    `}`,
    ``,
    `// ${methodName} validates input and computes a deterministic checksum.`,
    `func (e *${typeName}) ${methodName}(count int, tag string) (${typeName}Result, error) {`,
    `\tif count < 0 {`,
    `\t\treturn ${typeName}Result{}, errors.New("negative batch count")`,
    `\t}`,
    `\tvar checksum uint64 = 1469598103934665603`,
    `\tmarker := strings.TrimSpace(tag) + ":macidea_bench_needle_${pkgIndex}"`,
    `\tfor i := 0; i < count; i++ {`,
    `\t\tchecksum ^= uint64(i + ${pkgIndex * 31 + fileIndex + 1})`,
    `\t\tchecksum *= 1099511628211`,
    `\t}`,
    `\treturn ${typeName}Result{`,
    `\t\tProcessedCount: count,`,
    `\t\tChecksum: checksum,`,
    `\t\tSummary: fmt.Sprintf("%s/%s/%d", e.NodeID, marker, checksum),`,
    `\t}, nil`,
    `}`,
    ``,
  ];
  for (let h = 0; h < 4; h += 1) {
    lines.push(
      `// Helper${typeName}Pass${h} formats intermediate pipeline metrics.`,
      `func Helper${typeName}Pass${h}(input string, scale int) string {`,
      `\treturn fmt.Sprintf("pass=${h} pkg=${pkgName} file=${fileIndex} scale=%d val=%s", scale, input)`,
      `}`,
      ``,
    );
  }
  return lines.join("\n");
}

function generateRustFileContent(modIndex, fileIndex) {
  const structName = `TelemetryEngine${pad2(modIndex)}Unit${pad2(fileIndex)}`;
  const fnName = `compute_batch_${pad2(modIndex)}_${pad2(fileIndex)}`;
  const lines = [
    `//! Deterministic module ${modIndex}/${fileIndex} for MacIDEA integration benchmark.`,
    ``,
    `/// Configuration and state for ${structName}.`,
    `#[derive(Debug, Clone)]`,
    `pub struct ${structName} {`,
    `    pub node_id: String,`,
    `    pub shard: usize,`,
    `    pub retries: u32,`,
    `}`,
    ``,
    `/// Aggregated batch result produced by ${structName}.`,
    `#[derive(Debug, Clone, PartialEq, Eq)]`,
    `pub struct ${structName}Outcome {`,
    `    pub processed: usize,`,
    `    pub digest: u64,`,
    `    pub label: String,`,
    `}`,
    ``,
    `pub trait ${structName}Runner {`,
    `    fn execute_plan(&self, count: usize, needle: &str) -> ${structName}Outcome;`,
    `}`,
    ``,
    `impl ${structName} {`,
    `    pub fn new(node_id: impl Into<String>) -> Self {`,
    `        Self {`,
    `            node_id: node_id.into(),`,
    `            shard: ${modIndex * 17 + fileIndex},`,
    `            retries: ${(fileIndex % 4) + 1},`,
    `        }`,
    `    }`,
    ``,
    `    pub fn ${fnName}(&self, count: usize, tag: &str) -> ${structName}Outcome {`,
    `        let mut digest: u64 = 0xcbf29ce484222325;`,
    `        for idx in 0..count {`,
    `            digest ^= (idx as u64).wrapping_add(${modIndex * 31 + fileIndex + 1});`,
    `            digest = digest.wrapping_mul(0x100000001b3);`,
    `        }`,
    `        ${structName}Outcome {`,
    `            processed: count,`,
    `            digest,`,
    `            label: format!("{}:{}:macidea_bench_needle_${modIndex}", self.node_id, tag),`,
    `        }`,
    `    }`,
    `}`,
    ``,
    `impl ${structName}Runner for ${structName} {`,
    `    fn execute_plan(&self, count: usize, needle: &str) -> ${structName}Outcome {`,
    `        self.${fnName}(count, needle)`,
    `    }`,
    `}`,
    ``,
  ];
  for (let h = 0; h < 4; h += 1) {
    lines.push(
      `pub fn helper_${pad2(modIndex)}_${pad2(fileIndex)}_step_${h}(value: u64) -> u64 {`,
      `    value.wrapping_mul(${h + 3}).wrapping_add(${modIndex * 13 + fileIndex + h})`,
      `}`,
      ``,
    );
  }
  return lines.join("\n");
}

function generatePythonFileContent(pkgIndex, fileIndex) {
  const clsName = `PipelineWorker${pad2(pkgIndex)}Unit${pad2(fileIndex)}`;
  const fnName = `run_pipeline_${pad2(pkgIndex)}_${pad2(fileIndex)}`;
  const lines = [
    `"""Deterministic module ${pkgIndex}/${fileIndex} for MacIDEA integration benchmark."""`,
    ``,
    `from dataclasses import dataclass`,
    `from typing import Dict, List`,
    ``,
    ``,
    `@dataclass(frozen=True)`,
    `class ${clsName}Report:`,
    `    """Structured execution report for ${clsName}."""`,
    `    processed: int`,
    `    checksum: int`,
    `    tag: str`,
    ``,
    ``,
    `class ${clsName}:`,
    `    """Deterministic benchmark worker class."""`,
    ``,
    `    def __init__(self, node_id: str, shard: int = ${pkgIndex * 19 + fileIndex}) -> None:`,
    `        self.node_id = node_id`,
    `        self.shard = shard`,
    `        self.marker = "macidea_bench_needle_${pkgIndex}"`,
    ``,
    `    def process_batch(self, count: int, tag: str) -> ${clsName}Report:`,
    `        checksum = 1469598103934665603`,
    `        for idx in range(count):`,
    `            checksum = ((checksum ^ (idx + ${pkgIndex * 29 + fileIndex + 1})) * 1099511628211) & 0xFFFFFFFFFFFFFFFF`,
    `        return ${clsName}Report(processed=count, checksum=checksum, tag=f"{self.node_id}:{tag}:{self.marker}")`,
    ``,
    `    def summary_map(self, tags: List[str]) -> Dict[str, int]:`,
    `        return {item: len(item) + self.shard for item in tags}`,
    ``,
    ``,
    `def ${fnName}(node_id: str, count: int = 16) -> ${clsName}Report:`,
    `    worker = ${clsName}(node_id=node_id)`,
    `    return worker.process_batch(count=count, tag="macidea_bench_needle_${pkgIndex}")`,
    ``,
  ];
  for (let h = 0; h < 4; h += 1) {
    lines.push(
      `def helper_${pad2(pkgIndex)}_${pad2(fileIndex)}_pass_${h}(scale: int) -> str:`,
      `    return f"pass=${h} pkg=${pkgIndex} file=${fileIndex} scale={scale}"`,
      ``,
      ``,
    );
  }
  return lines.join("\n");
}

function initGitRepoWithFastImport(repoDir, filesMap, commitCount) {
  execText("git", ["init", "-q", "-b", "main", repoDir]);
  const authors = [
    ["Alice Chen", "alice@bench.macidea.local"],
    ["Bob Patel", "bob@bench.macidea.local"],
    ["Carol Lin", "carol@bench.macidea.local"],
  ];
  const prefixes = ["feat", "fix", "perf", "refactor", "test"];
  const chunks = [];
  const baseTs = 1730000000;
  const sortedPaths = Object.keys(filesMap).sort();

  // Commit 1: add all baseline files.
  chunks.push(`commit refs/heads/main\n`);
  chunks.push(`mark :1\n`);
  chunks.push(`author ${authors[0][0]} <${authors[0][1]}> ${baseTs} +0000\n`);
  chunks.push(`committer ${authors[0][0]} <${authors[0][1]}> ${baseTs} +0000\n`);
  const initMsg = "feat(core): initial deterministic benchmark fixture\n";
  chunks.push(`data ${Buffer.byteLength(initMsg)}\n${initMsg}`);
  for (const relPath of sortedPaths) {
    const content = filesMap[relPath];
    const buf = Buffer.from(content, "utf8");
    chunks.push(`M 100644 inline ${relPath}\ndata ${buf.length}\n${content}\n`);
  }

  // Subsequent commits modify 2 deterministic files each to build realistic git history + diffs.
  const mutablePaths = sortedPaths.filter(
    (p) => p.endsWith(".go") || p.endsWith(".rs") || p.endsWith(".py") || p.endsWith(".md"),
  );
  const trackedContents = { ...filesMap };
  for (let c = 2; c <= commitCount; c += 1) {
    const author = authors[c % authors.length];
    const prefix = prefixes[c % prefixes.length];
    const ts = baseTs + c * 3600;
    const msg = `${prefix}(module-${pad2(c % 20)}): deterministic revision #${c} macidea_history_marker\n`;
    chunks.push(`commit refs/heads/main\n`);
    chunks.push(`mark :${c}\n`);
    chunks.push(`author ${author[0]} <${author[1]}> ${ts} +0000\n`);
    chunks.push(`committer ${author[0]} <${author[1]}> ${ts} +0000\n`);
    chunks.push(`data ${Buffer.byteLength(msg)}\n${msg}`);
    chunks.push(`from :${c - 1}\n`);

    for (let slot = 0; slot < Math.min(2, mutablePaths.length); slot += 1) {
      const target = mutablePaths[(c * 3 + slot) % mutablePaths.length];
      const commentToken = target.endsWith(".py") ? "#" : "//";
      const updated = `${trackedContents[target]}${commentToken} revision ${c} slot ${slot}\n`;
      trackedContents[target] = updated;
      const buf = Buffer.from(updated, "utf8");
      chunks.push(`M 100644 inline ${target}\ndata ${buf.length}\n${updated}\n`);
    }
  }
  chunks.push("done\n");

  execText("git", ["-C", repoDir, "fast-import", "--quiet"], {
    input: chunks.join(""),
    timeoutMs: 60_000,
    maxBuffer: 128 * 1024 * 1024,
  });
  execText("git", ["-C", repoDir, "reset", "--hard", "-q", "HEAD"], { timeoutMs: 30_000 });
}

function generateSyntheticFixture(baseDir, spec) {
  const dir = path.join(baseDir, spec.id);
  mkdirSync(dir, { recursive: true });
  const files = {};

  if (spec.language === "go") {
    files["go.mod"] = `module example.com/macidea-bench/${spec.id}\n\ngo 1.23\n`;
    files["README.md"] = `# ${spec.id}\n\nDeterministic Go benchmark fixture (${spec.packages} packages x ${spec.filesPerPackage} files).\n`;
    files["cmd/app/main.go"] = `package main

import "fmt"

func main() {
\tfmt.Println("macidea_bench_entrypoint_${spec.id}")
}
`;
    for (let p = 0; p < spec.packages; p += 1) {
      for (let f = 0; f < spec.filesPerPackage; f += 1) {
        const isTest = f === spec.filesPerPackage - 1 && spec.filesPerPackage >= 2;
        const rel = isTest
          ? `pkg/pkg${pad2(p)}/unit_${pad2(f)}_test.go`
          : `pkg/pkg${pad2(p)}/unit_${pad2(f)}.go`;
        files[rel] = generateGoFileContent(p, f, isTest);
      }
    }
  } else if (spec.language === "rust") {
    files["Cargo.toml"] = `[package]\nname = "${spec.id.replace(/-/g, "_")}"\nversion = "0.1.0"\nedition = "2021"\n`;
    files["README.md"] = `# ${spec.id}\n\nDeterministic Rust benchmark fixture (${spec.packages} modules x ${spec.filesPerPackage} files).\n`;
    const libLines = [];
    for (let p = 0; p < spec.packages; p += 1) {
      libLines.push(`pub mod mod_${pad2(p)};`);
      const modLines = [];
      for (let f = 0; f < spec.filesPerPackage; f += 1) {
        modLines.push(`pub mod unit_${pad2(f)};`);
        files[`src/mod_${pad2(p)}/unit_${pad2(f)}.rs`] = generateRustFileContent(p, f);
      }
      files[`src/mod_${pad2(p)}/mod.rs`] = `${modLines.join("\n")}\n`;
    }
    files["src/lib.rs"] = `${libLines.join("\n")}\n`;
    files["src/main.rs"] = `fn main() {\n    println!("macidea_bench_entrypoint_${spec.id}");\n}\n`;
  } else if (spec.language === "python") {
    files["pyproject.toml"] = `[project]\nname = "${spec.id}"\nversion = "0.1.0"\nrequires-python = ">=3.11"\n`;
    files["README.md"] = `# ${spec.id}\n\nDeterministic Python benchmark fixture (${spec.packages} subpackages x ${spec.filesPerPackage} files).\n`;
    files["src/app/__init__.py"] = `"""Benchmark root package."""\n`;
    files["src/app/main.py"] = `def main() -> str:\n    return "macidea_bench_entrypoint_${spec.id}"\n`;
    for (let p = 0; p < spec.packages; p += 1) {
      files[`src/app/pkg_${pad2(p)}/__init__.py`] = `"""Subpackage ${p}."""\n`;
      for (let f = 0; f < spec.filesPerPackage; f += 1) {
        files[`src/app/pkg_${pad2(p)}/unit_${pad2(f)}.py`] = generatePythonFileContent(p, f);
      }
    }
  } else {
    throw new Error(`Unsupported synthetic fixture language: ${spec.language}`);
  }

  initGitRepoWithFastImport(dir, files, spec.commits);
  return {
    id: spec.id,
    name: spec.name,
    tier: spec.tier,
    language: spec.language,
    origin: "synthetic-deterministic",
    root: dir,
    queries: spec.queries,
  };
}

function generateDeepGitFixture(baseDir, commitCount = 1000) {
  const dir = path.join(baseDir, `deep-git-${commitCount}`);
  mkdirSync(dir, { recursive: true });
  const files = {};
  for (let i = 0; i < 40; i += 1) {
    files[`src/component_${pad2(i)}.go`] = generateGoFileContent(i % 10, i, false);
  }
  files["go.mod"] = "module example.com/macidea-bench/deep-git\n\ngo 1.23\n";
  files["README.md"] = `# Deep Git Fixture (${commitCount} commits)\n`;
  initGitRepoWithFastImport(dir, files, commitCount);
  return {
    id: `deep-git-${commitCount}`,
    name: `Deep Git History (${commitCount} commits)`,
    tier: "git-deep",
    language: "go",
    origin: "synthetic-deterministic",
    root: dir,
    queries: {
      textQuery: "macidea_bench_needle_0",
      symbolQuery: "OrderEngine00Unit00",
      fileQuery: "component_00.go",
      historyFilterTerm: "perf(module-",
    },
  };
}

function detectRepoLanguage(root) {
  if (existsSync(path.join(root, "go.mod"))) return "go";
  if (existsSync(path.join(root, "Cargo.toml"))) return "rust";
  if (
    existsSync(path.join(root, "pyproject.toml")) ||
    existsSync(path.join(root, "setup.py")) ||
    existsSync(path.join(root, "requirements.txt"))
  ) {
    return "python";
  }
  if (existsSync(path.join(root, "package.json"))) {
    if (existsSync(path.join(root, "tsconfig.json")) || existsSync(path.join(root, "packages"))) {
      return "typescript";
    }
    return "javascript";
  }
  return "mixed";
}

function discoverRealOssRepos(reposDir) {
  if (!reposDir || !existsSync(reposDir)) return [];
  const repos = [];
  for (const name of readdirSync(reposDir).sort()) {
    const full = path.join(reposDir, name);
    let st;
    try {
      st = statSync(full);
    } catch {
      continue;
    }
    if (!st.isDirectory()) continue;
    const language = detectRepoLanguage(full);
    const gitCommit = execText("git", ["-C", full, "rev-parse", "--short", "HEAD"], { allowFailure: true });
    repos.push({
      id: `large-oss-${name}`,
      name,
      tier: "large",
      language,
      origin: "real-oss",
      root: full,
      gitHeadShort: gitCommit,
      queries: null, // Auto-derived from the repo's real symbols/files inside core_runner.py
    });
  }
  return repos;
}

// ============================================================================
// Embedded Python 3 Runners (macOS proc_pid_rusage + libmacidea_core ctypes)
// ============================================================================

const PYTHON_RUSAGE_PREAMBLE = `
import ctypes, json, os, pathlib, statistics, subprocess, sys, time

_LIBSYS = ctypes.CDLL("/usr/lib/libSystem.B.dylib")

class _RusageInfoV4(ctypes.Structure):
    _fields_ = [
        ("ri_uuid", ctypes.c_uint8 * 16),
        ("ri_user_time", ctypes.c_uint64),
        ("ri_system_time", ctypes.c_uint64),
        ("ri_pkg_idle_wkups", ctypes.c_uint64),
        ("ri_interrupt_wkups", ctypes.c_uint64),
        ("ri_pageins", ctypes.c_uint64),
        ("ri_wired_size", ctypes.c_uint64),
        ("ri_resident_size", ctypes.c_uint64),
        ("ri_phys_footprint", ctypes.c_uint64),
        ("ri_proc_start_abstime", ctypes.c_uint64),
        ("ri_proc_exit_abstime", ctypes.c_uint64),
        ("ri_child_user_time", ctypes.c_uint64),
        ("ri_child_system_time", ctypes.c_uint64),
        ("ri_child_pkg_idle_wkups", ctypes.c_uint64),
        ("ri_child_interrupt_wkups", ctypes.c_uint64),
        ("ri_child_pageins", ctypes.c_uint64),
        ("ri_child_elapsed_abstime", ctypes.c_uint64),
        ("ri_diskio_bytesread", ctypes.c_uint64),
        ("ri_diskio_byteswritten", ctypes.c_uint64),
        ("ri_cpu_time_qos_default", ctypes.c_uint64),
        ("ri_cpu_time_qos_maintenance", ctypes.c_uint64),
        ("ri_cpu_time_qos_background", ctypes.c_uint64),
        ("ri_cpu_time_qos_utility", ctypes.c_uint64),
        ("ri_cpu_time_qos_legacy", ctypes.c_uint64),
        ("ri_cpu_time_qos_user_initiated", ctypes.c_uint64),
        ("ri_cpu_time_qos_user_interactive", ctypes.c_uint64),
        ("ri_billed_system_time", ctypes.c_uint64),
        ("ri_serviced_system_time", ctypes.c_uint64),
        ("ri_logical_writes", ctypes.c_uint64),
        ("ri_lifetime_max_phys_footprint", ctypes.c_uint64),
        ("ri_instructions", ctypes.c_uint64),
        ("ri_cycles", ctypes.c_uint64),
        ("ri_billed_energy", ctypes.c_uint64),
        ("ri_serviced_energy", ctypes.c_uint64),
        ("ri_interval_max_phys_footprint", ctypes.c_uint64),
        ("ri_runnable_time", ctypes.c_uint64),
    ]

class _MachTimebaseInfo(ctypes.Structure):
    _fields_ = [("numer", ctypes.c_uint32), ("denom", ctypes.c_uint32)]

_TB = _MachTimebaseInfo()
_LIBSYS.mach_timebase_info(ctypes.byref(_TB))
_NS_PER_TICK = (_TB.numer / _TB.denom) if _TB.denom else 1.0

def sample_rusage(pid):
    info = _RusageInfoV4()
    rc = _LIBSYS.proc_pid_rusage(int(pid), 4, ctypes.byref(info))
    if rc != 0:
        return None
    return {
        "userMs": (info.ri_user_time * _NS_PER_TICK) / 1e6,
        "sysMs": (info.ri_system_time * _NS_PER_TICK) / 1e6,
        "childUserMs": (info.ri_child_user_time * _NS_PER_TICK) / 1e6,
        "childSysMs": (info.ri_child_system_time * _NS_PER_TICK) / 1e6,
        "rssBytes": int(info.ri_resident_size),
        "physBytes": int(info.ri_phys_footprint),
        "peakPhysBytes": int(info.ri_lifetime_max_phys_footprint),
        "diskReadBytes": int(info.ri_diskio_bytesread),
        "diskWriteBytes": int(info.ri_diskio_byteswritten),
        "logicalWriteBytes": int(info.ri_logical_writes),
        "pageins": int(info.ri_pageins),
    }

def r2(v, d=3):
    return round(float(v), d) if v is not None else None

def mib(b, d=2):
    return round(float(b) / (1024.0 * 1024.0), d) if b is not None else None

def pct(values, q):
    if not values:
        return None
    s = sorted(values)
    if len(s) == 1:
        return r2(s[0], 3)
    if q == 0.5:
        m = len(s) // 2
        return r2(s[m] if len(s) % 2 == 1 else (s[m - 1] + s[m]) / 2.0, 3)
    idx = min(len(s) - 1, max(0, int((len(s) * q) + 0.999999) - 1))
    return r2(s[idx], 3)
`;

const CORE_PROJECT_RUNNER_PY = `${PYTHON_RUSAGE_PREAMBLE}

HIDDEN_DIRS = {
    ".git", ".worktree", ".worktrees", ".build", ".swiftpm", "node_modules",
    "target", "build", "DerivedData", ".gradle", ".next", "dist", "coverage",
    "design-qa-artifacts", ".idea"
}

LANG_EXTS = {
    "go": {".go"},
    "rust": {".rs"},
    "python": {".py", ".pyi"},
    "typescript": {".ts", ".tsx", ".js", ".jsx"},
    "javascript": {".js", ".jsx", ".ts", ".tsx"},
}

def scan_workspace_stats(root):
    file_count = 0
    total_bytes = 0
    total_lines = 0
    ext_counts = {}
    candidate_sources = []
    for dp, dns, fns in os.walk(root):
        dns[:] = [d for d in dns if d not in HIDDEN_DIRS]
        for fn in fns:
            if fn == ".DS_Store":
                continue
            full = os.path.join(dp, fn)
            try:
                st = os.lstat(full)
                if not os.path.isfile(full) or os.path.islink(full):
                    continue
                size = st.st_size
                file_count += 1
                total_bytes += size
                ext = pathlib.Path(fn).suffix.lower() or "<none>"
                ext_counts[ext] = ext_counts.get(ext, 0) + 1
                if size <= 512 * 1024:
                    with open(full, "rb") as fh:
                        raw = fh.read()
                    if b"\\x00" not in raw[:4096]:
                        total_lines += raw.count(b"\\n") + (1 if raw and not raw.endswith(b"\\n") else 0)
                        rel = os.path.relpath(full, root).replace(os.sep, "/")
                        if len(candidate_sources) < 5000:
                            candidate_sources.append((rel, ext, size))
            except OSError:
                continue
    return {
        "fileCount": file_count,
        "totalBytes": total_bytes,
        "totalMiB": mib(total_bytes, 2),
        "totalLoc": total_lines,
        "topExtensions": sorted(ext_counts.items(), key=lambda kv: (-kv[1], kv[0]))[:6],
    }, candidate_sources

def dir_total_bytes(root):
    total = 0
    for dp, dns, fns in os.walk(root):
        for fn in fns:
            try:
                st = os.lstat(os.path.join(dp, fn))
                if not os.path.islink(os.path.join(dp, fn)):
                    total += st.st_size
            except OSError:
                pass
    return total

def load_core(lib_path):
    lib = ctypes.CDLL(lib_path)
    lib.macidea_core_version.restype = ctypes.c_char_p
    lib.macidea_core_execute_json.argtypes = [ctypes.c_char_p]
    lib.macidea_core_execute_json.restype = ctypes.c_void_p
    lib.macidea_core_free_string.argtypes = [ctypes.c_void_p]
    return lib

def call_core(lib, command, payload, req_id="bench"):
    raw = json.dumps({"id": req_id, "command": command, "payload": payload}).encode("utf-8")
    ptr = lib.macidea_core_execute_json(raw)
    try:
        return json.loads(ctypes.string_at(ptr))
    finally:
        lib.macidea_core_free_string(ptr)

def measure_once(fn):
    pid = os.getpid()
    r0 = sample_rusage(pid)
    t0 = time.perf_counter()
    value = fn()
    wall_ms = (time.perf_counter() - t0) * 1000.0
    r1 = sample_rusage(pid)
    self_cpu = (r1["userMs"] - r0["userMs"]) + (r1["sysMs"] - r0["sysMs"])
    child_cpu = (r1["childUserMs"] - r0["childUserMs"]) + (r1["childSysMs"] - r0["childSysMs"])
    return value, {
        "wallMs": r2(wall_ms, 3),
        "selfCpuMs": r2(self_cpu, 3),
        "childCpuMs": r2(child_cpu, 3),
        "totalCpuMs": r2(self_cpu + child_cpu, 3),
        "rssBeforeMiB": mib(r0["rssBytes"], 2),
        "rssAfterMiB": mib(r1["rssBytes"], 2),
        "rssDeltaMiB": mib(r1["rssBytes"] - r0["rssBytes"], 2),
        "physBeforeMiB": mib(r0["physBytes"], 2),
        "physAfterMiB": mib(r1["physBytes"], 2),
        "physDeltaMiB": mib(r1["physBytes"] - r0["physBytes"], 2),
        "peakPhysMiB": mib(r1["peakPhysBytes"], 2),
        "diskReadBytes": int(max(0, r1["diskReadBytes"] - r0["diskReadBytes"])),
        "diskWriteBytes": int(max(0, r1["diskWriteBytes"] - r0["diskWriteBytes"])),
    }

def main():
    cfg = json.loads(sys.stdin.read())
    lib = load_core(cfg["coreLib"])
    root = cfg["root"]
    language = cfg["language"]
    iterations = int(cfg["iterations"])
    git_iterations = int(cfg["gitIterations"])
    provided_queries = cfg.get("queries")

    stats, candidate_sources = scan_workspace_stats(root)
    disk_bytes_before = dir_total_bytes(root)

    # Pick up to 50 representative source files matching primary language.
    preferred_exts = LANG_EXTS.get(language, {".go", ".rs", ".py", ".ts", ".js"})
    primary_sources = [c for c in candidate_sources if c[1] in preferred_exts and c[2] >= 200]
    if not primary_sources:
        primary_sources = [c for c in candidate_sources if c[2] >= 100]
    primary_sources.sort(key=lambda item: (-item[2], item[0]))
    sample_sources = primary_sources[:50]

    # 1. Cold workspace.snapshot
    snap_res, snap_m = measure_once(lambda: call_core(lib, "workspace.snapshot", {"root": root}))
    assert snap_res.get("ok"), snap_res
    snap_files = len(snap_res.get("data", {}).get("files", []))

    # 2. Cold workspace.searchIndex.warm
    warm_res, warm_m = measure_once(lambda: call_core(lib, "workspace.searchIndex.warm", {"root": root}))
    assert warm_res.get("ok"), warm_res
    warm_data = warm_res["data"]

    # 3. Document symbol extraction across up to 50 primary source files
    preloaded_buffers = []
    for rel, _, _ in sample_sources:
        try:
            with open(os.path.join(root, rel), "r", encoding="utf-8", errors="ignore") as fh:
                preloaded_buffers.append((rel, fh.read()))
        except OSError:
            pass
    doc_sym_times = []
    extracted_symbols = []
    def run_doc_symbols():
        total_syms = 0
        for rel, src in preloaded_buffers:
            t0 = time.perf_counter()
            r = call_core(lib, "workspace.documentSymbols", {"path": rel, "source": src})
            doc_sym_times.append((time.perf_counter() - t0) * 1000.0)
            if r.get("ok"):
                syms = r.get("data", {}).get("symbols", [])
                total_syms += len(syms)
                for s in syms:
                    name = s.get("name", "")
                    if len(name) >= 6 and name.isidentifier() and len(extracted_symbols) < 20:
                        extracted_symbols.append((name, rel))
        return total_syms
    doc_sym_total, doc_sym_m = measure_once(run_doc_symbols)

    # Derive realistic search queries if not explicitly supplied (e.g. for real OSS repos).
    if provided_queries:
        text_query = provided_queries["textQuery"]
        symbol_query = provided_queries["symbolQuery"]
        file_query = provided_queries["fileQuery"]
        history_filter_term = provided_queries.get("historyFilterTerm", "fix")
    else:
        symbol_query = extracted_symbols[0][0] if extracted_symbols else "config"
        file_query = pathlib.Path(sample_sources[0][0]).name if sample_sources else "README.md"
        text_query = symbol_query
        history_filter_term = "fix"

    # 4. Warm workspace.search (text search)
    text_times = []
    text_matches = []
    pid = os.getpid()
    r0 = sample_rusage(pid)
    for idx in range(iterations):
        t0 = time.perf_counter()
        res = call_core(lib, "workspace.search", {
            "root": root,
            "query": text_query,
            "caseSensitive": False,
            "wholeWords": False,
            "regularExpression": False,
            "maxResults": 200,
        })
        text_times.append((time.perf_counter() - t0) * 1000.0)
        assert res.get("ok"), res
        text_matches.append(len(res["data"].get("matches", [])))
    r1 = sample_rusage(pid)
    text_search_result = {
        "query": text_query,
        "iterations": iterations,
        "p50Ms": pct(text_times, 0.5),
        "p95Ms": pct(text_times, 0.95),
        "p99Ms": pct(text_times, 0.99) if len(text_times) >= 100 else None,
        "maxMs": r2(max(text_times), 3),
        "totalCpuMs": r2((r1["userMs"] - r0["userMs"]) + (r1["sysMs"] - r0["sysMs"]), 3),
        "matches": text_matches[0] if text_matches else 0,
    }

    # 5. Warm workspace.searchEverywhere (symbol + file queries)
    se_symbol_times = []
    se_symbol_counts = {"total": 0, "type": 0, "symbol": 0, "symbolOrType": 0, "file": 0, "content": 0}
    r0 = sample_rusage(pid)
    for idx in range(iterations):
        t0 = time.perf_counter()
        res = call_core(lib, "workspace.searchEverywhere", {
            "root": root,
            "query": symbol_query,
            "caseSensitive": False,
            "wholeWords": False,
            "regularExpression": False,
            "maxResults": 200,
            "maxFileResults": 50,
            "maxContentResults": 50,
            "maxSymbolResults": 50,
        })
        se_symbol_times.append((time.perf_counter() - t0) * 1000.0)
        assert res.get("ok"), res
        if idx == 0:
            matches = res["data"].get("matches", [])
            se_symbol_counts["total"] = len(matches)
            for m in matches:
                k = m.get("kind", "")
                if k in se_symbol_counts:
                    se_symbol_counts[k] += 1
            se_symbol_counts["symbolOrType"] = se_symbol_counts["type"] + se_symbol_counts["symbol"]
    r1 = sample_rusage(pid)
    search_everywhere_symbol = {
        "query": symbol_query,
        "iterations": iterations,
        "p50Ms": pct(se_symbol_times, 0.5),
        "p95Ms": pct(se_symbol_times, 0.95),
        "p99Ms": pct(se_symbol_times, 0.99) if len(se_symbol_times) >= 100 else None,
        "maxMs": r2(max(se_symbol_times), 3),
        "totalCpuMs": r2((r1["userMs"] - r0["userMs"]) + (r1["sysMs"] - r0["sysMs"]), 3),
        "matches": se_symbol_counts,
    }

    se_file_times = []
    se_file_matches = 0
    r0 = sample_rusage(pid)
    for idx in range(iterations):
        t0 = time.perf_counter()
        res = call_core(lib, "workspace.searchEverywhere", {
            "root": root,
            "query": file_query,
            "caseSensitive": False,
            "wholeWords": False,
            "regularExpression": False,
            "maxResults": 200,
            "maxFileResults": 50,
            "maxContentResults": 50,
            "maxSymbolResults": 50,
        })
        se_file_times.append((time.perf_counter() - t0) * 1000.0)
        assert res.get("ok"), res
        if idx == 0:
            se_file_matches = len(res["data"].get("matches", []))
    r1 = sample_rusage(pid)
    search_everywhere_file = {
        "query": file_query,
        "iterations": iterations,
        "p50Ms": pct(se_file_times, 0.5),
        "p95Ms": pct(se_file_times, 0.95),
        "p99Ms": pct(se_file_times, 0.99) if len(se_file_times) >= 100 else None,
        "maxMs": r2(max(se_file_times), 3),
        "totalCpuMs": r2((r1["userMs"] - r0["userMs"]) + (r1["sysMs"] - r0["sysMs"]), 3),
        "matches": se_file_matches,
    }

    # 6. Git Core operations (supports standard repos, worktree .git files, and nested roots)
    git_metrics = None
    def _git_out(args):
        try:
            p = subprocess.run(["git", "-C", root] + args, capture_output=True, text=True, timeout=15)
            return p.stdout.strip() if p.returncode == 0 else None
        except OSError:
            return None

    if _git_out(["rev-parse", "--is-inside-work-tree"]) == "true":
        git_out = _git_out

        commit_count_str = git_out(["rev-list", "--count", "HEAD"])
        commit_count = int(commit_count_str) if commit_count_str and commit_count_str.isdigit() else None
        is_shallow = git_out(["rev-parse", "--is-shallow-repository"]) == "true"

        # git.status
        st_times = []
        st_cpu = 0.0
        st_info = {}
        for idx in range(git_iterations):
            res, m = measure_once(lambda: call_core(lib, "git.status", {"root": root}))
            assert res.get("ok"), res
            st_times.append(m["wallMs"])
            st_cpu += m["totalCpuMs"]
            if idx == 0:
                st_info = {
                    "branch": res["data"].get("branch"),
                    "changeCount": len(res["data"].get("changes", [])),
                }

        # git.historyPage (paged, limit=200)
        hp_times = []
        hp_page2_times = []
        hp_cpu = 0.0
        hp_commits = 0
        hp_page2_commits = 0
        first_commit_hash = None
        for idx in range(git_iterations):
            res, m = measure_once(lambda: call_core(lib, "git.historyPage", {
                "root": root,
                "limit": 200,
                "order": "date",
            }))
            assert res.get("ok"), res
            hp_times.append(m["wallMs"])
            hp_cpu += m["totalCpuMs"]
            commits = res["data"].get("commits", [])
            cursor = res["data"].get("nextCursor") or res["data"].get("cursor")
            if idx == 0:
                hp_commits = len(commits)
                if commits:
                    first_commit_hash = commits[0].get("hash")
            if cursor:
                res2, m2 = measure_once(lambda: call_core(lib, "git.historyPage", {
                    "root": root,
                    "cursor": cursor,
                    "limit": 200,
                    "order": "date",
                }))
                if res2.get("ok"):
                    hp_page2_times.append(m2["wallMs"])
                    hp_cpu += m2["totalCpuMs"]
                    if idx == 0:
                        hp_page2_commits = len(res2["data"].get("commits", []))
                    cursor2 = res2["data"].get("nextCursor") or res2["data"].get("cursor")
                    if cursor2:
                        call_core(lib, "git.historyCursorClose", {"root": root, "cursor": cursor2})
                else:
                    call_core(lib, "git.historyCursorClose", {"root": root, "cursor": cursor})

        # git.historyPage (backend filtered)
        hf_times = []
        hf_cpu = 0.0
        hf_commits = 0
        for idx in range(git_iterations):
            res, m = measure_once(lambda: call_core(lib, "git.historyPage", {
                "root": root,
                "limit": 100,
                "order": "date",
                "filter": {"textTerms": [history_filter_term]},
            }))
            assert res.get("ok"), res
            hf_times.append(m["wallMs"])
            hf_cpu += m["totalCpuMs"]
            if idx == 0:
                hf_commits = len(res["data"].get("commits", []))
            cursor = res["data"].get("nextCursor") or res["data"].get("cursor")
            if cursor:
                call_core(lib, "git.historyCursorClose", {"root": root, "cursor": cursor})

        # git.diff on a real commit using paths from git.commitFiles
        diff_metrics = None
        if first_commit_hash:
            cf = call_core(lib, "git.commitFiles", {"root": root, "commit": first_commit_hash})
            cf_files = cf.get("data", {}).get("files", []) if cf.get("ok") else []
            diff_paths = [
                f["path"] for f in cf_files
                if f.get("path") and not f["path"].endswith((".png", ".jpg", ".gif", ".ico", ".pdf", ".zip"))
            ][:3]
            if diff_paths:
                df_times = []
                df_cpu = 0.0
                df_hunks = 0
                df_rows = 0
                for idx in range(git_iterations):
                    res, m = measure_once(lambda: call_core(lib, "git.diff", {
                        "root": root,
                        "pathspecs": diff_paths,
                        "commit": first_commit_hash,
                    }))
                    assert res.get("ok"), res
                    df_times.append(m["wallMs"])
                    df_cpu += m["totalCpuMs"]
                    if idx == 0:
                        df_hunks = len(res["data"].get("hunks", []))
                        df_rows = len(res["data"].get("rows", []))
                diff_metrics = {
                    "commitShort": first_commit_hash[:8],
                    "pathCount": len(diff_paths),
                    "p50Ms": pct(df_times, 0.5),
                    "p95Ms": pct(df_times, 0.95),
                    "avgCpuMs": r2(df_cpu / git_iterations, 3),
                    "hunks": df_hunks,
                    "rows": df_rows,
                }

        git_metrics = {
            "commitCount": commit_count,
            "isShallow": is_shallow,
            "status": {
                "p50Ms": pct(st_times, 0.5),
                "p95Ms": pct(st_times, 0.95),
                "avgCpuMs": r2(st_cpu / git_iterations, 3),
                **st_info,
            },
            "historyPaged": {
                "limit": 200,
                "commitsReturned": hp_commits,
                "p50Ms": pct(hp_times, 0.5),
                "p95Ms": pct(hp_times, 0.95),
                "page2CommitsReturned": hp_page2_commits if hp_page2_times else None,
                "page2P50Ms": pct(hp_page2_times, 0.5) if hp_page2_times else None,
                "avgCpuMs": r2(hp_cpu / git_iterations, 3),
            },
            "historyFiltered": {
                "filterTerm": history_filter_term,
                "commitsReturned": hf_commits,
                "p50Ms": pct(hf_times, 0.5),
                "p95Ms": pct(hf_times, 0.95),
                "avgCpuMs": r2(hf_cpu / git_iterations, 3),
            },
            "diff": diff_metrics,
        }

    # 7. Index invalidation & memory reclamation
    inv_res, inv_m = measure_once(lambda: call_core(lib, "workspace.searchIndex.invalidate", {"root": root}))
    assert inv_res.get("ok"), inv_res

    disk_bytes_after = dir_total_bytes(root)
    final_rusage = sample_rusage(pid)

    output = {
        "coreVersion": lib.macidea_core_version().decode("utf-8"),
        "workspaceStats": stats,
        "workspaceDiskDeltaBytes": int(disk_bytes_after - disk_bytes_before),
        "snapshot": {
            "visibleFiles": snap_files,
            **snap_m,
        },
        "indexWarm": {
            "fileCount": warm_data.get("fileCount"),
            "symbolCount": warm_data.get("symbolCount"),
            "postingCount": warm_data.get("postingCount"),
            "rebuilt": warm_data.get("rebuilt"),
            **warm_m,
        },
        "documentSymbols": {
            "filesSampled": len(preloaded_buffers),
            "totalSymbols": doc_sym_total,
            "perFileP50Ms": pct(doc_sym_times, 0.5),
            "perFileP95Ms": pct(doc_sym_times, 0.95),
            **doc_sym_m,
        },
        "textSearch": text_search_result,
        "searchEverywhereSymbol": search_everywhere_symbol,
        "searchEverywhereFile": search_everywhere_file,
        "git": git_metrics,
        "indexInvalidate": {
            "wallMs": inv_m["wallMs"],
            "physBeforeMiB": inv_m["physBeforeMiB"],
            "physAfterMiB": inv_m["physAfterMiB"],
            "reclaimedMiB": r2((inv_m["physBeforeMiB"] or 0) - (inv_m["physAfterMiB"] or 0), 2),
        },
        "processTotals": {
            "peakPhysFootprintMiB": mib(final_rusage["peakPhysBytes"], 2),
            "finalPhysFootprintMiB": mib(final_rusage["physBytes"], 2),
            "finalRssMiB": mib(final_rusage["rssBytes"], 2),
            "totalSelfCpuMs": r2(final_rusage["userMs"] + final_rusage["sysMs"], 2),
            "totalChildCpuMs": r2(final_rusage["childUserMs"] + final_rusage["childSysMs"], 2),
            "totalDiskReadMiB": mib(final_rusage["diskReadBytes"], 2),
            "totalDiskWriteMiB": mib(final_rusage["diskWriteBytes"], 2),
        },
    }
    print(json.dumps(output))

if __name__ == "__main__":
    main()
`;

const LARGE_FILE_VDOC_RUNNER_PY = `${PYTHON_RUSAGE_PREAMBLE}

def main():
    cfg = json.loads(sys.stdin.read())
    lib = ctypes.CDLL(cfg["coreLib"])
    lib.macidea_core_free_string.argtypes = [ctypes.c_void_p]
    lib.macidea_vdoc_open.argtypes = [ctypes.c_char_p]
    lib.macidea_vdoc_open.restype = ctypes.c_void_p
    lib.macidea_vdoc_read_lines.argtypes = [ctypes.c_uint64, ctypes.c_uint64, ctypes.c_uint64, ctypes.c_uint64]
    lib.macidea_vdoc_read_lines.restype = ctypes.c_void_p
    lib.macidea_vdoc_find.argtypes = [ctypes.c_uint64, ctypes.c_char_p, ctypes.c_int32, ctypes.c_uint64, ctypes.c_uint64]
    lib.macidea_vdoc_find.restype = ctypes.c_void_p
    lib.macidea_vdoc_close.argtypes = [ctypes.c_uint64]
    lib.macidea_vdoc_close.restype = ctypes.c_int32

    def decode_free(ptr):
        try:
            return json.loads(ctypes.string_at(ptr))
        finally:
            lib.macidea_core_free_string(ptr)

    file_path = cfg["filePath"]
    iterations = int(cfg["iterations"])
    pid = os.getpid()

    base_r = sample_rusage(pid)
    t0 = time.perf_counter()
    opened = decode_free(lib.macidea_vdoc_open(file_path.encode("utf-8")))
    open_ms = (time.perf_counter() - t0) * 1000.0
    after_open_r = sample_rusage(pid)
    assert opened.get("ok"), opened
    info = opened["data"]
    handle = int(info["handle"])
    line_count = int(info["lineCount"])

    # Viewport page reads at 0%, 50%, 99% (120 lines per viewport)
    offsets = [0, max(0, line_count // 2), max(0, line_count - 150)]
    page_times = []
    r_before_read = sample_rusage(pid)
    for _ in range(iterations):
        for off in offsets:
            t0 = time.perf_counter()
            pg = decode_free(lib.macidea_vdoc_read_lines(handle, off, 120, 512))
            page_times.append((time.perf_counter() - t0) * 1000.0)
            assert pg.get("ok"), pg
    r_after_read = sample_rusage(pid)

    # Streaming find (case-sensitive & case-insensitive) across entire file
    cs_times = []
    ci_times = []
    cs_matches = 0
    ci_matches = 0
    r_before_find = sample_rusage(pid)
    for idx in range(iterations):
        t0 = time.perf_counter()
        res_cs = decode_free(lib.macidea_vdoc_find(handle, b"MACIDEA_VDOC_MARKER_99", 1, 200, 0))
        cs_times.append((time.perf_counter() - t0) * 1000.0)
        assert res_cs.get("ok"), res_cs
        if idx == 0:
            cs_matches = len(res_cs["data"]["matches"])

        t0 = time.perf_counter()
        res_ci = decode_free(lib.macidea_vdoc_find(handle, b"macidea_vdoc_marker_99", 0, 200, 0))
        ci_times.append((time.perf_counter() - t0) * 1000.0)
        assert res_ci.get("ok"), res_ci
        if idx == 0:
            ci_matches = len(res_ci["data"]["matches"])
    r_after_find = sample_rusage(pid)

    t0 = time.perf_counter()
    closed = lib.macidea_vdoc_close(handle)
    close_ms = (time.perf_counter() - t0) * 1000.0
    after_close_r = sample_rusage(pid)
    assert closed == 1

    print(json.dumps({
        "fileBytes": int(info["byteLength"]),
        "fileMiB": mib(info["byteLength"], 2),
        "lineCount": line_count,
        "open": {
            "wallMs": r2(open_ms, 3),
            "cpuMs": r2((after_open_r["userMs"] - base_r["userMs"]) + (after_open_r["sysMs"] - base_r["sysMs"]), 3),
            "physBeforeMiB": mib(base_r["physBytes"], 2),
            "physAfterMiB": mib(after_open_r["physBytes"], 2),
            "physDeltaMiB": mib(after_open_r["physBytes"] - base_r["physBytes"], 2),
            "rssDeltaMiB": mib(after_open_r["rssBytes"] - base_r["rssBytes"], 2),
        },
        "readLines": {
            "linesPerPage": 120,
            "samples": len(page_times),
            "p50Ms": pct(page_times, 0.5),
            "p95Ms": pct(page_times, 0.95),
            "p99Ms": pct(page_times, 0.99) if len(page_times) >= 100 else None,
            "maxMs": r2(max(page_times), 3),
            "cpuMs": r2((r_after_read["userMs"] - r_before_read["userMs"]) + (r_after_read["sysMs"] - r_before_read["sysMs"]), 3),
            "physAfterMiB": mib(r_after_read["physBytes"], 2),
        },
        "find": {
            "iterations": iterations,
            "caseSensitiveP50Ms": pct(cs_times, 0.5),
            "caseSensitiveP95Ms": pct(cs_times, 0.95),
            "caseSensitiveMatches": cs_matches,
            "caseInsensitiveP50Ms": pct(ci_times, 0.5),
            "caseInsensitiveP95Ms": pct(ci_times, 0.95),
            "caseInsensitiveMatches": ci_matches,
            "cpuMs": r2((r_after_find["userMs"] - r_before_find["userMs"]) + (r_after_find["sysMs"] - r_before_find["sysMs"]), 3),
            "physAfterMiB": mib(r_after_find["physBytes"], 2),
        },
        "close": {
            "wallMs": r2(close_ms, 3),
            "physAfterMiB": mib(after_close_r["physBytes"], 2),
            "peakPhysMiB": mib(after_close_r["peakPhysBytes"], 2),
            "reclaimedMiB": mib(r_after_find["physBytes"] - after_close_r["physBytes"], 2),
        },
    }))

if __name__ == "__main__":
    main()
`;

const DB_SIDECAR_RUNNER_PY = `${PYTHON_RUSAGE_PREAMBLE}
import sqlite3

def main():
    cfg = json.loads(sys.stdin.read())
    sidecar = cfg["sidecar"]
    db_path = cfg["dbPath"]
    iterations = int(cfg["iterations"])

    # Create deterministic SQLite fixture (1,000 rows).
    conn = sqlite3.connect(db_path)
    conn.execute("CREATE TABLE items (id INTEGER PRIMARY KEY, category TEXT NOT NULL, score REAL NOT NULL, note TEXT NOT NULL)")
    conn.executemany(
        "INSERT INTO items (id, category, score, note) VALUES (?, ?, ?, ?)",
        [(i, f"cat-{i % 10}", (i * 1.37) % 100.0, f"bench_item_{i:04d}") for i in range(1, 1001)],
    )
    conn.commit()
    conn.close()

    query_payload = {
        "connection": {"kind": "sqlite", "path": db_path, "readOnly": True},
        "sql": "SELECT category, COUNT(*) AS cnt, ROUND(AVG(score), 2) AS avg_score FROM items GROUP BY category ORDER BY category",
        "limit": 100,
    }

    # 1. One-shot CLI invocations
    oneshot_times = []
    oneshot_rows = 0
    for idx in range(iterations):
        req = json.dumps({"id": f"oneshot-{idx}", "method": "query", "params": query_payload})
        t0 = time.perf_counter()
        proc = subprocess.run([sidecar], input=req, capture_output=True, text=True, timeout=15)
        oneshot_times.append((time.perf_counter() - t0) * 1000.0)
        assert proc.returncode == 0, proc.stderr
        resp = json.loads(proc.stdout)
        assert resp.get("ok"), resp
        if idx == 0:
            oneshot_rows = len(resp.get("result", {}).get("rows", []))

    # 2. Persistent --serve NDJSON mode
    proc = subprocess.Popen(
        [sidecar, "--serve"],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        bufsize=1,
    )
    serve_times = []
    serve_cold_ms = None
    serve_rusage = None
    try:
        # Warmup query (opens SQLite pool in persistent session)
        t0 = time.perf_counter()
        proc.stdin.write(json.dumps({"id": "serve-warm", "method": "query", "params": query_payload}) + "\\n")
        proc.stdin.flush()
        line = proc.stdout.readline()
        serve_cold_ms = (time.perf_counter() - t0) * 1000.0
        resp = json.loads(line)
        assert resp.get("ok"), resp

        for idx in range(iterations):
            t0 = time.perf_counter()
            proc.stdin.write(json.dumps({"id": f"serve-{idx}", "method": "query", "params": query_payload}) + "\\n")
            proc.stdin.flush()
            line = proc.stdout.readline()
            serve_times.append((time.perf_counter() - t0) * 1000.0)
            resp = json.loads(line)
            assert resp.get("ok"), resp

        serve_rusage = sample_rusage(proc.pid)
    finally:
        try:
            if proc.stdin:
                proc.stdin.close()
            proc.wait(timeout=5)
        except Exception:
            proc.kill()
            proc.wait(timeout=3)

    oneshot_p50 = pct(oneshot_times, 0.5)
    serve_p50 = pct(serve_times, 0.5)
    print(json.dumps({
        "sqliteRows": 1000,
        "resultGroups": oneshot_rows,
        "iterations": iterations,
        "oneShot": {
            "p50Ms": oneshot_p50,
            "p95Ms": pct(oneshot_times, 0.95),
            "p99Ms": pct(oneshot_times, 0.99) if len(oneshot_times) >= 100 else None,
            "maxMs": r2(max(oneshot_times), 3),
        },
        "serveNdjson": {
            "firstQueryMs": r2(serve_cold_ms, 3),
            "warmP50Ms": serve_p50,
            "warmP95Ms": pct(serve_times, 0.95),
            "warmP99Ms": pct(serve_times, 0.99) if len(serve_times) >= 100 else None,
            "warmMaxMs": r2(max(serve_times), 3),
            "physFootprintMiB": mib(serve_rusage["physBytes"], 2) if serve_rusage else None,
            "peakPhysFootprintMiB": mib(serve_rusage["peakPhysBytes"], 2) if serve_rusage else None,
            "rssMiB": mib(serve_rusage["rssBytes"], 2) if serve_rusage else None,
            "cpuMs": r2(serve_rusage["userMs"] + serve_rusage["sysMs"], 2) if serve_rusage else None,
        },
        "speedupFactor": r2(oneshot_p50 / serve_p50, 2) if (oneshot_p50 and serve_p50 and serve_p50 > 0) else None,
    }))

if __name__ == "__main__":
    main()
`;

const PROCESS_TREE_SAMPLER_PY = `${PYTHON_RUSAGE_PREAMBLE}

def list_tree(root_pid):
    env_c = dict(os.environ)
    env_c["LC_ALL"] = "C"
    out = subprocess.check_output(["/bin/ps", "-axo", "pid=,ppid=,rss=,%cpu=,comm="], text=True, env=env_c)
    lstart_out = subprocess.check_output(["/bin/ps", "-axo", "pid=,lstart="], text=True, env=env_c)
    start_by_pid = {}
    for line in lstart_out.splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) == 2 and parts[0].isdigit():
            start_by_pid[int(parts[0])] = parts[1].strip()
    table = {}
    for line in out.splitlines():
        parts = line.strip().split(None, 4)
        if len(parts) < 5:
            continue
        pid, ppid, rss_kib, cpu_pct, comm = int(parts[0]), int(parts[1]), int(parts[2]), float(parts[3]), parts[4]
        table[pid] = (ppid, rss_kib, cpu_pct, comm)
    if root_pid not in table:
        return None
    members = {root_pid}
    while True:
        grown = members | {p for p, v in table.items() if v[0] in members}
        if grown == members:
            break
        members = grown
    procs = []
    for p in sorted(members):
        ppid, rss_kib, cpu_pct, comm = table[p]
        ru = sample_rusage(p)
        procs.append({
            "pid": p,
            "ppid": ppid,
            "startKey": start_by_pid.get(p),
            "program": pathlib.Path(comm).name,
            "rssBytes": ru["rssBytes"] if ru else rss_kib * 1024,
            "physBytes": ru["physBytes"] if ru else None,
            "peakPhysBytes": ru["peakPhysBytes"] if ru else None,
            "cpuMs": (ru["userMs"] + ru["sysMs"]) if ru else None,
            "childCpuMs": (ru["childUserMs"] + ru["childSysMs"]) if ru else None,
            "diskReadBytes": ru["diskReadBytes"] if ru else None,
            "diskWriteBytes": ru["diskWriteBytes"] if ru else None,
            "psCpuPct": cpu_pct,
        })
    return {
        "ts": time.monotonic(),
        "rootPid": root_pid,
        "processCount": len(procs),
        "treeRssBytes": sum(p["rssBytes"] or 0 for p in procs),
        "treePhysBytes": sum(p["physBytes"] or 0 for p in procs if p["physBytes"] is not None),
        "treePeakPhysBytes": sum((p["peakPhysBytes"] or p["physBytes"] or 0) for p in procs),
        "rootPhysBytes": procs[0]["physBytes"] if procs and procs[0]["pid"] == root_pid else None,
        "rootPeakPhysBytes": procs[0]["peakPhysBytes"] if procs and procs[0]["pid"] == root_pid else None,
        "rootRssBytes": procs[0]["rssBytes"] if procs and procs[0]["pid"] == root_pid else None,
        "treeCpuMs": sum(p["cpuMs"] or 0.0 for p in procs),
        "rootChildCpuMs": procs[0]["childCpuMs"] if procs and procs[0]["pid"] == root_pid else 0.0,
        "treeDiskReadBytes": sum(p["diskReadBytes"] or 0 for p in procs),
        "treeDiskWriteBytes": sum(p["diskWriteBytes"] or 0 for p in procs),
        "processes": procs,
    }

def main():
    root_pid = int(sys.argv[1])
    duration_sec = float(sys.argv[2])
    interval_sec = float(sys.argv[3]) if len(sys.argv) > 3 else 0.25
    samples = []
    start = time.monotonic()
    while True:
        snap = list_tree(root_pid)
        if snap is None:
            break
        samples.append(snap)
        elapsed = time.monotonic() - start
        if elapsed >= duration_sec:
            break
        time.sleep(min(interval_sec, max(0.05, duration_sec - elapsed)))

    if not samples:
        print(json.dumps({"error": "process_exited_before_sampling"}))
        return

    first, last = samples[0], samples[-1]
    dt_ms = max(1.0, (last["ts"] - first["ts"]) * 1000.0)
    # Include cumulative exited child CPU (rootChildCpuMs) alongside live tree CPU so
    # helpers that finish during the sampling window are never dropped from interval CPU %.
    first_total_cpu = first["treeCpuMs"] + (first["rootChildCpuMs"] or 0.0)
    last_total_cpu = last["treeCpuMs"] + (last["rootChildCpuMs"] or 0.0)
    d_cpu_ms = max(0.0, last_total_cpu - first_total_cpu)
    interval_cpu_pct = (d_cpu_ms / dt_ms) * 100.0 if len(samples) >= 2 else None

    rss_vals = [mib(s["treeRssBytes"], 2) for s in samples]
    phys_vals = [mib(s["treePhysBytes"], 2) for s in samples]
    root_phys_vals = [mib(s["rootPhysBytes"], 2) for s in samples if s["rootPhysBytes"] is not None]
    observed_peak_by_pid = {}
    observed_start_by_pid = {}
    for s in samples:
        for p in s["processes"]:
            pid_key = p["pid"]
            p_peak = p["peakPhysBytes"] or p["physBytes"] or 0
            if p_peak > observed_peak_by_pid.get(pid_key, 0):
                observed_peak_by_pid[pid_key] = p_peak
            if p.get("startKey") and pid_key not in observed_start_by_pid:
                observed_start_by_pid[pid_key] = p["startKey"]

    # For a single-process tree, kernel lifetime peak is inherently simultaneous.
    # For multi-process trees, use the maximum simultaneous sampled tree sum to avoid
    # summing disjoint per-process lifetime peaks, and report the lifetime sum separately.
    simultaneous_peak_phys = max(phys_vals)
    if len(observed_peak_by_pid) == 1 and last["rootPeakPhysBytes"] is not None:
        peak_phys = max(simultaneous_peak_phys, mib(last["rootPeakPhysBytes"], 2))
    else:
        peak_phys = simultaneous_peak_phys
    lifetime_peak_sum_upper_bound = mib(sum(observed_peak_by_pid.values()), 2)

    child_summary = [
        {
            "program": p["program"],
            "rssMiB": mib(p["rssBytes"], 2),
            "physFootprintMiB": mib(p["physBytes"], 2),
            "peakPhysFootprintMiB": mib(p["peakPhysBytes"], 2),
        }
        for p in last["processes"]
        if p["pid"] != root_pid
    ]

    print(json.dumps({
        "sampleCount": len(samples),
        "sampleDurationMs": r2(dt_ms, 1),
        "treeProcessCount": last["processCount"],
        "observedProcesses": [
            {"pid": p, "startKey": observed_start_by_pid.get(p)}
            for p in sorted(observed_peak_by_pid.keys())
        ],
        "rootRssMiB": mib(last["rootRssBytes"], 2),
        "rootPhysFootprintMiB": pct(root_phys_vals, 0.5) if root_phys_vals else None,
        "rootPeakPhysFootprintMiB": mib(last["rootPeakPhysBytes"], 2),
        "settledTreeRssMiB": pct(rss_vals, 0.5),
        "settledTreePhysFootprintMiB": pct(phys_vals, 0.5),
        "peakTreePhysFootprintMiB": r2(peak_phys, 2),
        "lifetimePeakSumUpperBoundMiB": r2(lifetime_peak_sum_upper_bound, 2),
        "totalCpuMs": r2(last_total_cpu, 2),
        "intervalCpuPct": r2(interval_cpu_pct, 2) if interval_cpu_pct is not None else None,
        "diskReadMiB": mib(last["treeDiskReadBytes"], 2),
        "diskWriteMiB": mib(last["treeDiskWriteBytes"], 2),
        "childProcesses": child_summary,
    }))

if __name__ == "__main__":
    main()
`;

/**
 * Runs a Python helper inside its own tracked process group so timeouts or
 * interrupts cleanly tear down both Python and any spawned children (e.g. git,
 * macidea-db-sidecar).
 */
async function runPythonJson(scriptPath, stdinPayload, timeoutMs = 180_000, extraArgs = []) {
  const child = spawn("/usr/bin/python3", [scriptPath, ...extraArgs], {
    detached: true,
    stdio: ["pipe", "pipe", "pipe"],
  });
  const knownPids = captureInitialPidMap(child.pid);
  const childEntry = { child, knownPids, pgid: child.pid ?? null };
  ACTIVE_CHILDREN.add(childEntry);

  const stdoutChunks = [];
  const stderrChunks = [];
  let timedOut = false;

  child.stdout.on("data", (chunk) => stdoutChunks.push(chunk));
  child.stderr.on("data", (chunk) => stderrChunks.push(chunk));

  if (stdinPayload !== null) {
    child.stdin.on("error", () => {});
    child.stdin.end(JSON.stringify(stdinPayload));
  } else {
    child.stdin.end();
  }

  let timer = null;
  try {
    const exitResult = await new Promise((resolve, reject) => {
      timer = setTimeout(() => {
        timedOut = true;
        resolve({ code: null, signal: "TIMEOUT" });
      }, timeoutMs);
      child.once("error", reject);
      // Wait for 'close' rather than 'exit' so stdout/stderr streams finish draining before JSON.parse.
      child.once("close", (code, signal) => resolve({ code, signal }));
    });

    if (timedOut) {
      if (child.pid) {
        await terminateProcessTreeAsync(child, 3000, knownPids, child.pid);
      }
      throw new Error(
        `Python runner ${path.basename(scriptPath)} timed out after ${timeoutMs}ms`,
      );
    }

    // Ensure no orphaned child processes (e.g. git or db-sidecar) outlive the runner.
    if (child.pid) {
      await terminateProcessTreeAsync(child, 2000, knownPids, child.pid);
    }

    const stdoutText = Buffer.concat(stdoutChunks).toString("utf8").trim();
    const stderrText = Buffer.concat(stderrChunks).toString("utf8").trim();
    if (exitResult.code !== 0) {
      throw new Error(
        `Python runner ${path.basename(scriptPath)} failed (exit ${exitResult.code}, signal ${exitResult.signal}): ${stderrText}`,
      );
    }
    return JSON.parse(stdoutText);
  } finally {
    if (timer) clearTimeout(timer);
    if (child.pid) {
      await terminateProcessTreeAsync(child, 2000, knownPids, child.pid);
    }
    ACTIVE_CHILDREN.delete(childEntry);
  }
}

// ============================================================================
// Large-File Virtualized Fixture Generator
// ============================================================================

function generateLargeTextFile(filePath, targetMiB) {
  const targetBytes = Math.round(targetMiB * 1024 * 1024);
  const blockLines = [];
  const repeatsPerBlock = 2048;
  for (let i = 0; i < repeatsPerBlock; i += 1) {
    blockLines.push(
      `2026-12-07T00:00:00Z INFO worker=${pad2(i % 16)} request_id=req-${String(i).padStart(8, "0")} latency_ms=${pad2(i % 97)} status=200 payload=macidea_vdoc_stream_benchmark\n`,
    );
  }
  const blockBuf = Buffer.from(blockLines.join(""), "utf8");
  const markerLine = Buffer.from(
    "2026-12-07T00:00:00Z WARN worker=99 request_id=req-99999999 MACIDEA_VDOC_MARKER_99 status=200\n",
    "utf8",
  );
  // Stream fixed-size buffers directly to disk so even 2 GiB fixtures use O(1) Node memory.
  const fd = openSync(filePath, "w");
  try {
    let written = 0;
    let blockIndex = 0;
    while (written < targetBytes) {
      writeSync(fd, blockBuf);
      written += blockBuf.length;
      blockIndex += 1;
      if (blockIndex % 25 === 0) {
        writeSync(fd, markerLine);
        written += markerLine.length;
      }
    }
    // Always ensure at least one marker near the end of the file.
    writeSync(fd, markerLine);
  } finally {
    closeSync(fd);
  }
  return statSync(filePath).size;
}

// ============================================================================
// Isolated Real MacIDEA.app Launch & Reference IDE Observation
// ============================================================================

function recordSignpostLine(buckets, line) {
  if (!line.startsWith("MACIDEA_PERF_SIGNPOST ")) return;
  let name = null;
  let durationMs = null;
  for (const token of line.split(/\s+/)) {
    const eq = token.indexOf("=");
    if (eq <= 0) continue;
    const k = token.slice(0, eq);
    const v = token.slice(eq + 1);
    if (k === "name") name = v;
    else if (k === "duration_ms") durationMs = Number(v);
  }
  if (name && Number.isFinite(durationMs)) {
    if (!buckets.has(name)) buckets.set(name, []);
    const list = buckets.get(name);
    // Bound retained samples per signpost key to avoid unbounded growth on noisy runs.
    if (list.length < 4096) list.push(durationMs);
  }
}

function summarizeSignpostBuckets(buckets) {
  const result = {};
  for (const [name, values] of buckets.entries()) {
    result[name] = {
      count: values.length,
      p50Ms: percentile(values, 0.5),
      p95Ms: percentile(values, 0.95),
      p99Ms: values.length >= 100 ? percentile(values, 0.99) : null,
      maxMs: round(Math.max(...values), 3),
    };
  }
  return result;
}

function prepareIsolatedMacIDEAApp(sourceAppPath, tempDir, bundleId) {
  const destApp = path.join(tempDir, "MacIDEA-bench.app");
  const cloneRes = spawnSync("/bin/cp", ["-cR", sourceAppPath, destApp], { encoding: "utf8", timeout: 60_000 });
  if (cloneRes.status !== 0) {
    rmSync(destApp, { recursive: true, force: true });
    execFileSync("/usr/bin/ditto", [sourceAppPath, destApp], { timeout: 120_000 });
  }
  const plistPath = path.join(destApp, "Contents/Info.plist");
  execFileSync("/usr/libexec/PlistBuddy", ["-c", `Set :CFBundleIdentifier ${bundleId}`, plistPath], {
    timeout: 10_000,
  });
  execFileSync("/usr/bin/codesign", ["--force", "--sign", "-", destApp], {
    stdio: "ignore",
    timeout: 60_000,
  });
  registerCleanup(() => {
    if (existsSync(LSREGISTER_BIN) && existsSync(destApp)) {
      spawnSync(LSREGISTER_BIN, ["-u", destApp], { stdio: "ignore", timeout: 10_000 });
    }
    spawnSync("/usr/bin/defaults", ["delete", bundleId], { stdio: "ignore", timeout: 5_000 });
    rmSync(destApp, { recursive: true, force: true });
  });
  return destApp;
}

function resetIsolatedHome(isolatedHome) {
  rmSync(isolatedHome, { recursive: true, force: true });
  for (const sub of [
    "Library/Application Support",
    "Library/Caches",
    "Library/Logs",
    "Library/Preferences",
    ".cache",
    ".config",
    ".local/share",
  ]) {
    mkdirSync(path.join(isolatedHome, sub), { recursive: true });
  }
}

async function runSingleMacIDEALaunch({
  appBundlePath,
  isolatedHome,
  projectDir,
  scenarioLabel,
  sampleSeconds,
  samplerScriptPath,
  readyTimeoutMs = 20_000,
}) {
  const binaryPath = path.join(appBundlePath, "Contents/MacOS/MacIDEA");
  const args = projectDir ? ["--open-project", projectDir] : [];
  const env = {
    ...process.env,
    HOME: isolatedHome,
    CFFIXED_USER_HOME: isolatedHome,
    XDG_CACHE_HOME: path.join(isolatedHome, ".cache"),
    XDG_CONFIG_HOME: path.join(isolatedHome, ".config"),
    XDG_DATA_HOME: path.join(isolatedHome, ".local/share"),
    MACIDEA_PERFORMANCE_BASELINE: "1",
    MACIDEA_PERFORMANCE_SCENARIO: scenarioLabel,
  };

  const MAX_DIAGNOSTIC_TAIL_CHARS = 16 * 1024;
  const MAX_LINE_REMAINDER_CHARS = 8 * 1024;
  let stdoutRemainder = "";
  let stderrRemainder = "";
  let stderrTail = "";
  const signpostBuckets = new Map();
  let readyLine = null;
  let readyWallMs = null;

  const appendBoundedTail = (existing, addition) => {
    const combined = existing + addition;
    return combined.length > MAX_DIAGNOSTIC_TAIL_CHARS
      ? combined.slice(-MAX_DIAGNOSTIC_TAIL_CHARS)
      : combined;
  };

  const processStreamLine = (line, isStdout) => {
    const trimmed = line.trim();
    if (!trimmed) return;
    if (isStdout && !readyLine && trimmed.startsWith("MACIDEA_BASELINE_READY ")) {
      readyLine = trimmed;
      readyWallMs = round(performance.now() - tStart, 1);
    }
    recordSignpostLine(signpostBuckets, trimmed);
  };

  const tStart = performance.now();
  // Spawn in its own process group (detached: true, without unref) so reparented
  // helper processes stay trackable via pgid and are terminated reliably on teardown.
  const child = spawn(binaryPath, args, {
    env,
    detached: true,
    stdio: ["ignore", "pipe", "pipe"],
  });
  const knownPids = captureInitialPidMap(child.pid);
  const childEntry = { child, knownPids, pgid: child.pid ?? null };
  ACTIVE_CHILDREN.add(childEntry);

  let exited = false;
  let exitCode = null;
  let exitSignal = null;
  child.on("exit", (code, sig) => {
    exited = true;
    exitCode = code;
    exitSignal = sig;
  });

  child.stdout.on("data", (chunk) => {
    const combined = stdoutRemainder + chunk.toString("utf8");
    const lines = combined.split("\n");
    stdoutRemainder = lines.pop() ?? "";
    if (stdoutRemainder.length > MAX_LINE_REMAINDER_CHARS) {
      stdoutRemainder = stdoutRemainder.slice(-MAX_LINE_REMAINDER_CHARS);
    }
    for (const line of lines) {
      processStreamLine(line, true);
    }
  });
  child.stderr.on("data", (chunk) => {
    const text = chunk.toString("utf8");
    stderrTail = appendBoundedTail(stderrTail, text);
    const combined = stderrRemainder + text;
    const lines = combined.split("\n");
    stderrRemainder = lines.pop() ?? "";
    if (stderrRemainder.length > MAX_LINE_REMAINDER_CHARS) {
      stderrRemainder = stderrRemainder.slice(-MAX_LINE_REMAINDER_CHARS);
    }
    for (const line of lines) {
      processStreamLine(line, false);
    }
  });

  try {
    const deadline = Date.now() + readyTimeoutMs;
    while (!readyLine && !exited && Date.now() < deadline) {
      await sleep(50);
    }
    if (!readyLine) {
      return {
        scenario: scenarioLabel,
        ok: false,
        error: exited
          ? `Exited before readiness (code=${exitCode}, signal=${exitSignal})`
          : `Timed out after ${readyTimeoutMs}ms waiting for MACIDEA_BASELINE_READY`,
        stderrTail: stderrTail.slice(-500),
      };
    }

    const elapsedMatch = readyLine.match(/elapsed_ms=(\d+)/);
    const residentMatch = readyLine.match(/resident_bytes=(\d+)/);
    const readyElapsedMs = elapsedMatch ? Number(elapsedMatch[1]) : null;
    const readyResidentMiB = residentMatch ? bytesToMiB(Number(residentMatch[1]), 2) : null;

    // Sample immediate ready snapshot + settle window via proc_pid_rusage.
    const immediateSnap = await runPythonJson(samplerScriptPath, null, 10_000, [
      String(child.pid),
      "0.05",
      "0.05",
    ]);
    mergeObservedProcesses(knownPids, immediateSnap?.observedProcesses);
    if (!immediateSnap || immediateSnap.error) {
      return {
        scenario: scenarioLabel,
        ok: false,
        error: `Immediate process sampling failed: ${immediateSnap?.error || "empty sample"}`,
        stderrTail: stderrTail.slice(-500),
      };
    }

    const settledSnap = await runPythonJson(
      samplerScriptPath,
      null,
      Math.max(15_000, Math.round((sampleSeconds + 10) * 1000)),
      [String(child.pid), String(sampleSeconds), "0.25"],
    );
    mergeObservedProcesses(knownPids, settledSnap?.observedProcesses);
    if (!settledSnap || settledSnap.error) {
      return {
        scenario: scenarioLabel,
        ok: false,
        error: `Settle process sampling failed: ${settledSnap?.error || "empty sample"}`,
        stderrTail: stderrTail.slice(-500),
      };
    }
    if (exited || !isPidAlive(child.pid)) {
      return {
        scenario: scenarioLabel,
        ok: false,
        error: `Process exited before settle window completed (code=${exitCode}, signal=${exitSignal})`,
        stderrTail: stderrTail.slice(-500),
      };
    }

    if (stdoutRemainder) processStreamLine(stdoutRemainder, true);
    if (stderrRemainder) processStreamLine(stderrRemainder, false);
    const signposts = summarizeSignpostBuckets(signpostBuckets);

    return {
      scenario: scenarioLabel,
      ok: true,
      readyElapsedMs,
      wallToReadyMs: readyWallMs,
      readyResidentMiB,
      readyPhysFootprintMiB: immediateSnap.settledTreePhysFootprintMiB,
      settledTreeRssMiB: settledSnap.settledTreeRssMiB,
      settledTreePhysFootprintMiB: settledSnap.settledTreePhysFootprintMiB,
      peakTreePhysFootprintMiB: settledSnap.peakTreePhysFootprintMiB,
      treeProcessCount: settledSnap.treeProcessCount,
      childProcesses: settledSnap.childProcesses,
      startupAndSettleCpuMs: settledSnap.totalCpuMs,
      settledIntervalCpuPct: settledSnap.intervalCpuPct,
      diskReadMiB: settledSnap.diskReadMiB,
      diskWriteMiB: settledSnap.diskWriteMiB,
      signposts,
    };
  } finally {
    if (child.pid) {
      const stopped = await terminateProcessTreeAsync(child, 4000, knownPids, child.pid);
      if (!stopped) {
        console.error(`[bench] Warning: PID ${child.pid} (or helper in pgid ${child.pid}) did not terminate cleanly`);
      }
    }
    ACTIVE_CHILDREN.delete(childEntry);
  }
}

function findRunningExactBinaryPids(binaryFullPath) {
  const out = execText("/bin/ps", ["-axo", "pid=,comm="], { allowFailure: true });
  if (!out) return [];
  const pids = [];
  for (const line of out.split("\n")) {
    const trimmed = line.trim();
    if (!trimmed) continue;
    const idx = trimmed.search(/\s/);
    if (idx <= 0) continue;
    const pid = Number(trimmed.slice(0, idx));
    const comm = trimmed.slice(idx).trim();
    if (comm === binaryFullPath && Number.isInteger(pid)) {
      pids.push(pid);
    }
  }
  return pids;
}

async function observeReferenceIde(refIdePath, samplerScriptPath, options, sampleProjectDir) {
  if (!refIdePath || !existsSync(refIdePath)) return null;
  const plist = readPlistJson(path.join(refIdePath, "Contents/Info.plist")) || {};
  const execName = plist.CFBundleExecutable || "goland";
  const binaryPath = path.join(refIdePath, "Contents/MacOS", execName);
  const existingPids = findRunningExactBinaryPids(binaryPath);

  if (existingPids.length > 0) {
    // NEVER disturb or kill a user's pre-existing IDE session: observe read-only.
    const rootPid = existingPids[0];
    const snap = await runPythonJson(samplerScriptPath, null, 15_000, [String(rootPid), "2.0", "0.5"]);
    if (!snap || snap.error) {
      return {
        name: plist.CFBundleName || path.basename(refIdePath, ".app"),
        version: plist.CFBundleShortVersionString || null,
        mode: "passive-sample-failed",
        error: snap?.error || "empty sample",
      };
    }
    return {
      name: plist.CFBundleName || path.basename(refIdePath, ".app"),
      version: plist.CFBundleShortVersionString || null,
      mode: "passive-preexisting-session",
      note: "Reference IDE was already running before the benchmark started. Sampled read-only without interrupting or terminating the user's active session.",
      observedPidCount: existingPids.length,
      rootRssMiB: snap.rootRssMiB,
      rootPhysFootprintMiB: snap.rootPhysFootprintMiB,
      rootPeakPhysFootprintMiB: snap.rootPeakPhysFootprintMiB,
      treeRssMiB: snap.settledTreeRssMiB,
      treePhysFootprintMiB: snap.settledTreePhysFootprintMiB,
      peakTreePhysFootprintMiB: snap.peakTreePhysFootprintMiB,
      lifetimePeakSumUpperBoundMiB: snap.lifetimePeakSumUpperBoundMiB,
      treeProcessCount: snap.treeProcessCount,
      intervalCpuPct: snap.intervalCpuPct,
      childProcesses: snap.childProcesses,
    };
  }

  if (!options.allowReferenceIdeLaunch) {
    return {
      name: plist.CFBundleName || path.basename(refIdePath, ".app"),
      version: plist.CFBundleShortVersionString || null,
      mode: "disk-footprint-only",
      note: "Reference IDE is installed but not currently running. Pass --allow-reference-ide-launch to perform a bounded launch/teardown runtime sample.",
    };
  }

  // Bounded opt-in launch with strict process-group + verified start-time PID teardown.
  const args = sampleProjectDir ? [sampleProjectDir] : [];
  const child = spawn(binaryPath, args, { detached: true, stdio: "ignore" });
  const knownPids = captureInitialPidMap(child.pid);
  const childEntry = { child, knownPids, pgid: child.pid ?? null };
  ACTIVE_CHILDREN.add(childEntry);
  try {
    await sleep(Math.max(5000, Math.round(options.sampleSeconds * 1000)));
    if (child.pid) listRelatedPidsSync(child.pid, child.pid, knownPids);
    if (!isPidAlive(child.pid)) {
      return {
        name: plist.CFBundleName || path.basename(refIdePath, ".app"),
        version: plist.CFBundleShortVersionString || null,
        mode: "launched-exited-early",
      };
    }
    const snap = await runPythonJson(samplerScriptPath, null, 15_000, [
      String(child.pid),
      String(options.sampleSeconds),
      "0.5",
    ]);
    mergeObservedProcesses(knownPids, snap?.observedProcesses);
    if (!snap || snap.error) {
      return {
        name: plist.CFBundleName || path.basename(refIdePath, ".app"),
        version: plist.CFBundleShortVersionString || null,
        mode: "launched-sample-failed",
        error: snap?.error || "empty sample",
      };
    }
    return {
      name: plist.CFBundleName || path.basename(refIdePath, ".app"),
      version: plist.CFBundleShortVersionString || null,
      mode: "launched-bounded-sample",
      rootRssMiB: snap.rootRssMiB,
      rootPhysFootprintMiB: snap.rootPhysFootprintMiB,
      rootPeakPhysFootprintMiB: snap.rootPeakPhysFootprintMiB,
      treeRssMiB: snap.settledTreeRssMiB,
      treePhysFootprintMiB: snap.settledTreePhysFootprintMiB,
      peakTreePhysFootprintMiB: snap.peakTreePhysFootprintMiB,
      lifetimePeakSumUpperBoundMiB: snap.lifetimePeakSumUpperBoundMiB,
      treeProcessCount: snap.treeProcessCount,
      intervalCpuPct: snap.intervalCpuPct,
      childProcesses: snap.childProcesses,
    };
  } finally {
    if (plist.CFBundleIdentifier) {
      spawnSync("/usr/bin/osascript", ["-e", `tell application id "${plist.CFBundleIdentifier}" to quit`], {
        stdio: "ignore",
        timeout: 5_000,
      });
    }
    if (child.pid) {
      const stopped = await terminateProcessTreeAsync(child, 5000, knownPids, child.pid);
      if (!stopped) {
        console.error(`[bench] Warning: reference IDE PID ${child.pid} (or helper) did not terminate cleanly`);
      }
    }
    ACTIVE_CHILDREN.delete(childEntry);
  }
}

// ============================================================================
// Regression Comparison Engine
// ============================================================================

function isStandaloneSwiftFfiReport(report) {
  return Boolean(report && typeof report === "object" && report.ffi_swift_static && !report.benchmark);
}

function extractSwiftFfiMetrics(swiftFfi, add) {
  if (!swiftFfi || swiftFfi.skipped) return;
  const cases = swiftFfi.ffi_swift_static?.cases || {};
  const addCase = (caseName, keyPrefix, label, floorP50, floorP99) => {
    const c = cases[caseName];
    if (!c) return;
    add(`swiftFfi.${keyPrefix}.p50Ms`, "latency", `Swift-O ${label} p50`, "ms", c.total_swift_ms?.p50_ms, floorP50);
    add(`swiftFfi.${keyPrefix}.p99Ms`, "latency", `Swift-O ${label} p99`, "ms", c.total_swift_ms?.p99_ms, floorP99);
  };
  addCase("core.ping", "v1.corePing", "FFI v1 core.ping", 0.05, 0.1);
  addCase("editor.lineEdit", "v1.lineEdit", "FFI v1 editor.lineEdit (2.6 MiB)", 0.5, 1.0);
  addCase("editor.foldRegions", "v1.foldRegions", "FFI v1 editor.foldRegions (2.6 MiB)", 2.0, 4.0);
  addCase("editor.compute_diff", "v1.computeDiff", "FFI v1 editor.compute_diff (2.6 MiB)", 5.0, 10.0);
  addCase("macidea_vdoc_read_lines_60lines", "vdocRead60", "FFI vdoc read_lines (60 lines)", 0.05, 0.1);
  addCase("v2.stateless_line_edit", "v2.statelessLineEdit", "FFI v2 stateless_line_edit (2.6 MiB)", 0.05, 0.1);
  addCase("v2.doc_line_edit", "v2.docLineEdit", "FFI v2 doc_line_edit (Rope handle)", 0.02, 0.05);
  addCase("v2.doc_fold_regions_warm", "v2.docFoldRegionsWarm", "FFI v2 doc_fold_regions (warm handle)", 0.05, 0.1);
  addCase("v2.doc_diff_against_base", "v2.docDiffAgainstBase", "FFI v2 doc_diff_against_base (handle)", 0.05, 0.1);

  const sec = swiftFfi.security_framework_swift;
  if (sec) {
    add(
      "swiftFfi.security.par5Bundles.p50Ms",
      "latency",
      "Security startup parallel 5-bundle verify p50",
      "ms",
      sec.par_5bundles_cached_host_lazy_sidecar_ms?.p50_ms,
      2.0,
    );
    add(
      "swiftFfi.security.par5Bundles.p99Ms",
      "latency",
      "Security startup parallel 5-bundle verify p99",
      "ms",
      sec.par_5bundles_cached_host_lazy_sidecar_ms?.p99_ms,
      5.0,
    );
    add(
      "swiftFfi.security.httpSidecarCachedHost.p50Ms",
      "latency",
      "Security HTTP sidecar verify (cached host) p50",
      "ms",
      sec.http_sidecar_cached_host_ms?.p50_ms,
      1.0,
    );
  }

  const db = swiftFfi.db_sidecar_swift_e2e;
  if (db?.serve_supported && db.serve_ms) {
    add("swiftFfi.dbSidecar.serve.p50Ms", "latency", "Swift E2E DB sidecar --serve p50", "ms", db.serve_ms.p50_ms, 0.15);
    add("swiftFfi.dbSidecar.serve.p99Ms", "latency", "Swift E2E DB sidecar --serve p99", "ms", db.serve_ms.p99_ms, 0.3);
  }
  const http = swiftFfi.http_sidecar_swift_e2e;
  if (http?.serve_supported && http.serve_ms) {
    add("swiftFfi.httpSidecar.serve.p50Ms", "latency", "Swift E2E HTTP sidecar --serve p50", "ms", http.serve_ms.p50_ms, 0.15);
    add("swiftFfi.httpSidecar.serve.p99Ms", "latency", "Swift E2E HTTP sidecar --serve p99", "ms", http.serve_ms.p99_ms, 0.3);
  }
}

function extractComparableMetrics(report) {
  const metrics = new Map();
  const add = (key, category, label, unit, value, minAbsDelta) => {
    if (typeof value === "number" && Number.isFinite(value)) {
      metrics.set(key, { key, category, label, unit, value, minAbsDelta });
    }
  };

  if (isStandaloneSwiftFfiReport(report)) {
    extractSwiftFfiMetrics(report, add);
    return metrics;
  }

  // Disk & bundle footprint
  add("disk.macidea.totalMiB", "disk", "MacIDEA.app Total Bundle", "MiB", report.diskFootprint?.macidea?.totalDiskMiB, 1.0);
  add("disk.macidea.mainBinMiB", "disk", "MacIDEA Main Binary", "MiB", report.diskFootprint?.macidea?.mainBinaryDiskMiB, 1.0);
  add(
    "disk.macidea.pluginsMiB",
    "disk",
    "Official Plugins Total",
    "MiB",
    report.diskFootprint?.macidea?.officialPlugins?.totalDiskMiB,
    0.5,
  );

  // Per-project Rust Core integration metrics
  for (const proj of report.projects || []) {
    const p = proj.id;
    const tag = `${proj.name} (${proj.tier}/${proj.language})`;
    add(`project.${p}.snapshot.wallMs`, "latency", `${tag} snapshot wall`, "ms", proj.metrics?.snapshot?.wallMs, 1.0);
    add(`project.${p}.indexWarm.wallMs`, "latency", `${tag} index warm wall`, "ms", proj.metrics?.indexWarm?.wallMs, 1.0);
    add(`project.${p}.indexWarm.cpuMs`, "cpu", `${tag} index warm CPU`, "ms", proj.metrics?.indexWarm?.totalCpuMs, 2.0);
    add(`project.${p}.indexWarm.peakPhysMiB`, "memory", `${tag} index warm peak phys`, "MiB", proj.metrics?.indexWarm?.peakPhysMiB, 1.0);
    add(`project.${p}.docSymbols.wallMs`, "latency", `${tag} doc symbols wall`, "ms", proj.metrics?.documentSymbols?.wallMs, 1.0);
    add(`project.${p}.textSearch.p50Ms`, "latency", `${tag} text search p50`, "ms", proj.metrics?.textSearch?.p50Ms, 1.0);
    add(`project.${p}.textSearch.p95Ms`, "latency", `${tag} text search p95`, "ms", proj.metrics?.textSearch?.p95Ms, 1.0);
    add(`project.${p}.seSymbol.p50Ms`, "latency", `${tag} SearchEverywhere(sym) p50`, "ms", proj.metrics?.searchEverywhereSymbol?.p50Ms, 1.0);
    add(`project.${p}.seSymbol.p95Ms`, "latency", `${tag} SearchEverywhere(sym) p95`, "ms", proj.metrics?.searchEverywhereSymbol?.p95Ms, 1.0);
    add(`project.${p}.gitStatus.p50Ms`, "latency", `${tag} git.status p50`, "ms", proj.metrics?.git?.status?.p50Ms, 1.0);
    add(`project.${p}.gitHistory.p50Ms`, "latency", `${tag} git.historyPage p50`, "ms", proj.metrics?.git?.historyPaged?.p50Ms, 1.0);
    add(`project.${p}.gitHistoryFiltered.p50Ms`, "latency", `${tag} git.historyPage(filtered) p50`, "ms", proj.metrics?.git?.historyFiltered?.p50Ms, 1.0);
    add(`project.${p}.gitDiff.p50Ms`, "latency", `${tag} git.diff p50`, "ms", proj.metrics?.git?.diff?.p50Ms, 1.0);
    add(`project.${p}.peakPhysMiB`, "memory", `${tag} process peak phys`, "MiB", proj.metrics?.processTotals?.peakPhysFootprintMiB, 1.0);
    add(`project.${p}.workspaceDiskDeltaBytes`, "disk", `${tag} workspace disk delta`, "B", proj.metrics?.workspaceDiskDeltaBytes, 1);
  }

  // Deep Git fixture
  if (report.deepGit?.metrics) {
    const g = report.deepGit.metrics.git;
    add("deepGit.status.p50Ms", "latency", "DeepGit(1000) git.status p50", "ms", g?.status?.p50Ms, 1.0);
    add("deepGit.historyPage1.p50Ms", "latency", "DeepGit(1000) git.historyPage p1 p50", "ms", g?.historyPaged?.p50Ms, 1.0);
    add("deepGit.historyPage2.p50Ms", "latency", "DeepGit(1000) git.historyPage p2 p50", "ms", g?.historyPaged?.page2P50Ms, 1.0);
    add("deepGit.historyFiltered.p50Ms", "latency", "DeepGit(1000) git.historyPage filtered p50", "ms", g?.historyFiltered?.p50Ms, 1.0);
    add("deepGit.diff.p50Ms", "latency", "DeepGit(1000) git.diff p50", "ms", g?.diff?.p50Ms, 1.0);
  }

  // Large-file virtualized engine
  if (report.largeFileVdoc) {
    const v = report.largeFileVdoc;
    add("vdoc.open.wallMs", "latency", `LargeFile(${v.fileMiB}MiB) vdoc open`, "ms", v.open?.wallMs, 1.0);
    add("vdoc.open.physDeltaMiB", "memory", `LargeFile(${v.fileMiB}MiB) vdoc open phys delta`, "MiB", v.open?.physDeltaMiB, 1.0);
    add("vdoc.readLines.p50Ms", "latency", `LargeFile(${v.fileMiB}MiB) vdoc readLines p50`, "ms", v.readLines?.p50Ms, 0.5);
    add("vdoc.findCS.p50Ms", "latency", `LargeFile(${v.fileMiB}MiB) vdoc find(CS) p50`, "ms", v.find?.caseSensitiveP50Ms, 1.0);
    add("vdoc.findCI.p50Ms", "latency", `LargeFile(${v.fileMiB}MiB) vdoc find(CI) p50`, "ms", v.find?.caseInsensitiveP50Ms, 1.0);
  }

  // Database sidecar
  if (report.databaseSidecar) {
    const db = report.databaseSidecar;
    add("dbSidecar.oneShot.p50Ms", "latency", "macidea-db-sidecar SQLite one-shot p50", "ms", db.oneShot?.p50Ms, 1.0);
    add("dbSidecar.serve.p50Ms", "latency", "macidea-db-sidecar SQLite --serve p50", "ms", db.serveNdjson?.warmP50Ms, 0.5);
    add("dbSidecar.serve.physMiB", "memory", "macidea-db-sidecar --serve phys footprint", "MiB", db.serveNdjson?.physFootprintMiB, 1.0);
  }

  // Swift -O FFI ABI v1/v2, Startup Security & Persistent Sidecars (--serve)
  if (report.swiftFfi && !report.swiftFfi.skipped) {
    extractSwiftFfiMetrics(report.swiftFfi, add);
  }

  // GUI launches
  for (const launch of report.ideLaunch?.macideaRuns || []) {
    if (!launch.ok) continue;
    const s = launch.scenario;
    add(`gui.${s}.readyElapsedMs`, "latency", `MacIDEA GUI [${s}] ready elapsed`, "ms", launch.readyElapsedMs, 15.0);
    add(`gui.${s}.settledPhysMiB`, "memory", `MacIDEA GUI [${s}] settled phys footprint`, "MiB", launch.settledTreePhysFootprintMiB, 2.0);
    add(`gui.${s}.peakPhysMiB`, "memory", `MacIDEA GUI [${s}] peak phys footprint`, "MiB", launch.peakTreePhysFootprintMiB, 2.0);
    add(`gui.${s}.startupCpuMs`, "cpu", `MacIDEA GUI [${s}] startup+settle CPU`, "ms", launch.startupAndSettleCpuMs, 15.0);
  }

  return metrics;
}

function validateComparisonCompatibility(currentReport, baselineReport) {
  const incompatibleReasons = [];
  const warnings = [];

  const currStandalone = isStandaloneSwiftFfiReport(currentReport);
  const baseStandalone = isStandaloneSwiftFfiReport(baselineReport);
  if (currStandalone || baseStandalone) {
    if (currStandalone !== baseStandalone) {
      incompatibleReasons.push("cannot compare standalone bench-ffi-swift.sh report against full integration baseline report");
      return { incompatibleReasons, warnings };
    }
    if (currentReport.schema_version !== baselineReport.schema_version) {
      incompatibleReasons.push(
        `schema_version mismatch: current=${currentReport.schema_version} vs baseline=${baselineReport.schema_version}`,
      );
    }
    const currFix = currentReport.ffi_swift_static?.fixture_sha256 || null;
    const baseFix = baselineReport.ffi_swift_static?.fixture_sha256 || null;
    if (currFix && baseFix && currFix !== baseFix) {
      incompatibleReasons.push(`ffi fixture_sha256 mismatch: current=${currFix.slice(0, 12)} vs baseline=${baseFix.slice(0, 12)}`);
    }
    return { incompatibleReasons, warnings };
  }

  if (currentReport.schemaVersion !== baselineReport.schemaVersion) {
    incompatibleReasons.push(
      `schemaVersion mismatch: current=${currentReport.schemaVersion} vs baseline=${baselineReport.schemaVersion}`,
    );
  }
  if (currentReport.benchmark !== baselineReport.benchmark) {
    incompatibleReasons.push(
      `benchmark mismatch: current=${currentReport.benchmark} vs baseline=${baselineReport.benchmark}`,
    );
  }

  const currCfg = currentReport.config || {};
  const baseCfg = baselineReport.config || {};

  if (
    currCfg.largeFileMiB !== undefined &&
    baseCfg.largeFileMiB !== undefined &&
    currCfg.largeFileMiB !== baseCfg.largeFileMiB
  ) {
    incompatibleReasons.push(
      `largeFileMiB mismatch: current=${currCfg.largeFileMiB} MiB vs baseline=${baseCfg.largeFileMiB} MiB`,
    );
  }

  if (
    currCfg.skipIdeLaunch !== undefined &&
    baseCfg.skipIdeLaunch !== undefined &&
    currCfg.skipIdeLaunch !== baseCfg.skipIdeLaunch
  ) {
    incompatibleReasons.push(
      `skipIdeLaunch mismatch: current=${currCfg.skipIdeLaunch} vs baseline=${baseCfg.skipIdeLaunch}`,
    );
  }

  if (
    currCfg.skipSwiftFfi !== undefined &&
    baseCfg.skipSwiftFfi !== undefined &&
    currCfg.skipSwiftFfi !== baseCfg.skipSwiftFfi
  ) {
    incompatibleReasons.push(
      `skipSwiftFfi mismatch: current=${currCfg.skipSwiftFfi} vs baseline=${baseCfg.skipSwiftFfi}`,
    );
  }

  if (
    !currCfg.skipIdeLaunch &&
    !baseCfg.skipIdeLaunch &&
    currCfg.sampleSeconds !== undefined &&
    baseCfg.sampleSeconds !== undefined &&
    currCfg.sampleSeconds !== baseCfg.sampleSeconds
  ) {
    incompatibleReasons.push(
      `sampleSeconds mismatch: current=${currCfg.sampleSeconds}s vs baseline=${baseCfg.sampleSeconds}s`,
    );
  }

  if (Array.isArray(baseCfg.tiers) && Array.isArray(currCfg.tiers)) {
    const currTierSet = new Set(currCfg.tiers);
    const missingTiers = baseCfg.tiers.filter((t) => !currTierSet.has(t));
    if (missingTiers.length > 0) {
      incompatibleReasons.push(
        `tiers mismatch: baseline includes [${baseCfg.tiers.join(",")}] but current omitted [${missingTiers.join(",")}]`,
      );
    }
  }

  if (
    currCfg.iterations !== undefined &&
    baseCfg.iterations !== undefined &&
    currCfg.iterations !== baseCfg.iterations
  ) {
    incompatibleReasons.push(
      `iterations mismatch: current=${currCfg.iterations} vs baseline=${baseCfg.iterations}`,
    );
  }
  if (
    currCfg.gitIterations !== undefined &&
    baseCfg.gitIterations !== undefined &&
    currCfg.gitIterations !== baseCfg.gitIterations
  ) {
    incompatibleReasons.push(
      `gitIterations mismatch: current=${currCfg.gitIterations} vs baseline=${baseCfg.gitIterations}`,
    );
  }

  // Validate workload identity (project origin and pinned OSS git revision) for shared projects.
  const currProjectsById = new Map((currentReport.projects || []).map((p) => [p.id, p]));
  for (const baseProj of baselineReport.projects || []) {
    const currProj = currProjectsById.get(baseProj.id);
    if (!currProj) continue;
    if (currProj.origin !== baseProj.origin) {
      incompatibleReasons.push(
        `project ${baseProj.id} origin mismatch: current=${currProj.origin} vs baseline=${baseProj.origin}`,
      );
    }
    const baseHead = baseProj.gitHeadShort || null;
    const currHead = currProj.gitHeadShort || null;
    if (baseHead !== currHead) {
      incompatibleReasons.push(
        `project ${baseProj.id} gitHeadShort mismatch: current=${currHead || "none"} vs baseline=${baseHead || "none"}`,
      );
    }
  }

  return { incompatibleReasons, warnings };
}

function compareReports(currentReport, baselineReport, thresholdPct) {
  const { incompatibleReasons, warnings } = validateComparisonCompatibility(currentReport, baselineReport);
  const currMap = extractComparableMetrics(currentReport);
  const baseMap = extractComparableMetrics(baselineReport);
  const entries = [];
  const regressions = [];
  const improvements = [];
  const missingFromCurrent = [];
  const addedInCurrent = [];

  for (const [key, base] of baseMap.entries()) {
    const curr = currMap.get(key);
    if (!curr) {
      missingFromCurrent.push({
        key,
        category: base.category,
        label: base.label,
        unit: base.unit,
        baseline: base.value,
      });
      continue;
    }
    const delta = round(curr.value - base.value, 3);
    const deltaPct = base.value > 0 ? round(((curr.value - base.value) / base.value) * 100, 2) : null;
    let status = "OK";
    if (base.value <= 0) {
      if (delta >= curr.minAbsDelta) {
        status = "REGRESSION";
      } else if (delta <= -curr.minAbsDelta) {
        status = "IMPROVED";
      }
    } else if (deltaPct !== null && deltaPct > thresholdPct && delta >= curr.minAbsDelta) {
      status = "REGRESSION";
    } else if (deltaPct !== null && deltaPct < -thresholdPct && Math.abs(delta) >= curr.minAbsDelta) {
      status = "IMPROVED";
    }
    const row = {
      key,
      category: curr.category,
      label: curr.label,
      unit: curr.unit,
      baseline: base.value,
      current: curr.value,
      delta,
      deltaPct,
      minAbsDelta: curr.minAbsDelta,
      status,
    };
    entries.push(row);
    if (status === "REGRESSION") regressions.push(row);
    else if (status === "IMPROVED") improvements.push(row);
  }

  for (const [key, curr] of currMap.entries()) {
    if (!baseMap.has(key)) {
      addedInCurrent.push({
        key,
        category: curr.category,
        label: curr.label,
        unit: curr.unit,
        current: curr.value,
      });
    }
  }

  const failed =
    incompatibleReasons.length > 0 || missingFromCurrent.length > 0 || regressions.length > 0;

  return {
    thresholdPct,
    baselineRecordedAtUtc: baselineReport.host?.recordedAtUtc || baselineReport.generated_at_utc || null,
    baselineGitHead:
      baselineReport.host?.repository?.headShort ||
      (baselineReport.repo_head_sha ? baselineReport.repo_head_sha.slice(0, 8) : null),
    compatible: incompatibleReasons.length === 0,
    incompatibleConfigReasons: incompatibleReasons,
    configWarnings: warnings,
    comparedCount: entries.length,
    missingCount: missingFromCurrent.length,
    addedCount: addedInCurrent.length,
    regressionCount: regressions.length,
    improvementCount: improvements.length,
    failed,
    regressions,
    improvements,
    missingFromCurrent,
    addedInCurrent,
    entries,
  };
}

// ============================================================================
// Markdown Report Renderer
// ============================================================================

function fmt(v, suffix = "") {
  if (v === null || v === undefined || Number.isNaN(v)) return "—";
  return `${v}${suffix}`;
}

function renderComparisonBlock(lines, comparison) {
  if (!comparison) return;
  const c = comparison;
  lines.push("## Regression Comparison Summary");
  lines.push("");
  lines.push(
    `- **Threshold**: > **+${c.thresholdPct}%** (with noise floor guard) against baseline \`${c.baselineGitHead || "unknown"}\` (${c.baselineRecordedAtUtc || "unknown"})`,
  );
  lines.push(
    `- **Compared metrics**: ${c.comparedCount} · **Missing baseline metrics**: ${c.missingCount ?? 0} · **Regressions**: ${c.regressionCount} · **Improvements**: ${c.improvementCount}`,
  );
  if (c.incompatibleConfigReasons?.length > 0) {
    lines.push(`- **Config Compatibility**: **INCOMPATIBLE** (${c.incompatibleConfigReasons.join("; ")})`);
  }
  if (c.configWarnings?.length > 0) {
    lines.push(`- **Config Warnings**: ${c.configWarnings.join("; ")}`);
  }
  lines.push("");
  if (c.missingFromCurrent?.length > 0) {
    lines.push("### Missing Baseline Coverage (Fail-Closed)");
    lines.push("");
    lines.push("| Metric Key | Label | Baseline |");
    lines.push("| --- | --- | ---: |");
    for (const m of c.missingFromCurrent) {
      lines.push(`| \`${m.key}\` | ${m.label} | ${m.baseline} ${m.unit} |`);
    }
    lines.push("");
  }
  if (c.regressions.length > 0) {
    lines.push("### Flagged Regressions");
    lines.push("");
    lines.push("| Metric | Baseline | Current | Delta | Delta % |");
    lines.push("| --- | ---: | ---: | ---: | ---: |");
    for (const r of c.regressions) {
      const pctDisplay = r.deltaPct === null ? `**from ${r.baseline}**` : `**+${r.deltaPct}%**`;
      lines.push(`| ${r.label} | ${r.baseline} ${r.unit} | ${r.current} ${r.unit} | +${r.delta} ${r.unit} | ${pctDisplay} |`);
    }
    lines.push("");
  }
  if (c.improvements.length > 0) {
    lines.push("### Notable Improvements");
    lines.push("");
    lines.push("| Metric | Baseline | Current | Delta | Delta % |");
    lines.push("| --- | ---: | ---: | ---: | ---: |");
    for (const r of c.improvements) {
      const pctDisplay = r.deltaPct === null ? `from ${r.baseline}` : `${r.deltaPct}%`;
      lines.push(`| ${r.label} | ${r.baseline} ${r.unit} | ${r.current} ${r.unit} | ${r.delta} ${r.unit} | ${pctDisplay} |`);
    }
    lines.push("");
  }
}

function renderSwiftFfiSection(lines, swiftFfi, headingPrefix = "## 6.") {
  lines.push(`${headingPrefix} Swift \`-O\` FFI ABI v1/v2, Startup Security & Persistent Sidecars`);
  lines.push("");
  if (!swiftFfi) {
    lines.push("> [!NOTE] Swift `-O` FFI / sidecar benchmark not recorded.");
    lines.push("");
    return;
  }
  if (swiftFfi.skipped) {
    lines.push(`> [!NOTE] Swift \`-O\` FFI / sidecar benchmark skipped (${swiftFfi.reason || "disabled"}).`);
    lines.push("");
    return;
  }
  const ffi = swiftFfi.ffi_swift_static;
  if (ffi?.cases) {
    lines.push(
      `Fixture: **${fmt(ffi.fixture_mib)} MiB** (${fmt(ffi.fixture_lines)} lines, SHA-256 \`${(ffi.fixture_sha256 || "").slice(0, 12)}\`) · \`libmacidea_core.a\` SHA-256 \`${(swiftFfi.rust_archive_sha256 || "").slice(0, 12)}\``,
    );
    lines.push("");
    lines.push("| FFI Case | p50 (ms) | p95 (ms) | p99 (ms) | Req / Resp Bytes | N |");
    lines.push("| --- | ---: | ---: | ---: | ---: | ---: |");
    const order = [
      "core.ping",
      "editor.lineEdit",
      "v2.stateless_line_edit",
      "v2.doc_line_edit",
      "editor.foldRegions",
      "v2.doc_fold_regions_warm",
      "editor.compute_diff",
      "v2.doc_diff_against_base",
      "macidea_vdoc_read_lines_60lines",
    ];
    for (const name of order) {
      const c = ffi.cases[name];
      if (!c) continue;
      const t = c.total_swift_ms || {};
      lines.push(
        `| \`${name}\` | ${fmt(t.p50_ms)} | ${fmt(t.p95_ms)} | ${fmt(t.p99_ms)} | ${fmt(c.req_bytes ?? 0)} / ${fmt(c.resp_bytes ?? 0)} | ${fmt(t.n)} |`,
      );
    }
    lines.push("");
  }
  const sec = swiftFfi.security_framework_swift;
  if (sec) {
    lines.push("| Startup Security & Sidecar Verification | p50 (ms) | p95 (ms) | p99 (ms) | N |");
    lines.push("| --- | ---: | ---: | ---: | ---: |");
    const secRows = [
      ["Sequential 6-target (reopen host)", sec.seq_6targets_with_host_reopen_ms],
      ["Parallel 6-target (cached host)", sec.par_6targets_cached_host_ms],
      ["Parallel 5-bundle startup (cached host, lazy sidecar)", sec.par_5bundles_cached_host_lazy_sidecar_ms],
      ["HTTP sidecar verify (cached host)", sec.http_sidecar_cached_host_ms],
    ];
    for (const [label, s] of secRows) {
      if (!s) continue;
      lines.push(`| ${label} | ${fmt(s.p50_ms)} | ${fmt(s.p95_ms)} | ${fmt(s.p99_ms)} | ${fmt(s.n)} |`);
    }
    lines.push("");
  }
  const db = swiftFfi.db_sidecar_swift_e2e;
  const http = swiftFfi.http_sidecar_swift_e2e;
  if (db || http) {
    lines.push("| Persistent Sidecar (Swift E2E) | One-shot p50 / p99 (ms) | `--serve` p50 / p99 (ms) | Speedup (p50) |");
    lines.push("| --- | ---: | ---: | ---: |");
    for (const [label, entry] of [
      ["`macidea-db-sidecar` (SQLite)", db],
      ["`macidea-http-sidecar` (HTTP v2)", http],
    ]) {
      if (!entry) continue;
      const oneP50 = entry.oneshot_ms?.p50_ms;
      const oneP99 = entry.oneshot_ms?.p99_ms;
      const srvP50 = entry.serve_ms?.p50_ms;
      const srvP99 = entry.serve_ms?.p99_ms;
      const speedup =
        typeof oneP50 === "number" && typeof srvP50 === "number" && srvP50 > 0
          ? `**${round(oneP50 / srvP50, 1)}x**`
          : "—";
      lines.push(
        `| ${label} | ${fmt(oneP50)} / ${fmt(oneP99)} | ${fmt(srvP50)} / ${fmt(srvP99)} | ${speedup} |`,
      );
    }
    lines.push("");
  }
}

function renderMarkdownReport(report) {
  const lines = [];
  if (isStandaloneSwiftFfiReport(report)) {
    lines.push("# MacIDEA Swift `-O` FFI v2, Security & Persistent Sidecar Baseline");
    lines.push("");
    lines.push(
      `> **Recorded (UTC)**: \`${report.generated_at_utc || "unknown"}\` · **HEAD**: \`${(report.repo_head_sha || "unknown").slice(0, 8)}\` (dirty=\`${report.repo_worktree_dirty}\`) · **Schema**: \`${report.schema_version}\``,
    );
    lines.push("");
    renderComparisonBlock(lines, report.comparison);
    renderSwiftFfiSection(lines, report, "## 1.");
    return `${lines.join("\n")}\n`;
  }

  const h = report.host;
  lines.push("# MacIDEA Integration & System-Resource Benchmark Baseline");
  lines.push("");
  lines.push(`> **Recorded (UTC)**: \`${h.recordedAtUtc}\``);
  lines.push(
    `> **Host**: ${h.hardware.cpuBrand} (${h.hardware.logicalCores} logical cores, ${h.hardware.memoryGiB} GiB RAM, \`${h.hardware.arch}\`) · ${h.os.productName} ${h.os.productVersion} (\`${h.os.buildVersion}\`)`,
  );
  lines.push(
    `> **Repository**: branch \`${h.repository.branch}\`, HEAD \`${h.repository.headShort}\` (dirty=\`${h.repository.isDirty}\`) · **MacIDEA.app**: ${
      h.macideaApp
        ? `v${h.macideaApp.version} (build ${h.macideaApp.build}, rev \`${(h.macideaApp.buildGitRevision || "").slice(0, 8)}\`, release ${h.macideaApp.releaseDate})`
        : "not found"
    }`,
  );
  lines.push(
    `> **Host Load Avg**: start \`[${(h.loadAvgStart || []).join(", ")}]\` · end \`[${(h.loadAvgEnd || []).join(", ")}]\``,
  );
  lines.push("");

  // Regression comparison block first when present!
  renderComparisonBlock(lines, report.comparison);

  // 1. Disk & Bundle Footprint
  lines.push("## 1. Disk & Bundle Footprint");
  lines.push("");
  const df = report.diskFootprint;
  if (df.macidea) {
    const m = df.macidea;
    lines.push("| Component | Disk Size (MiB) | Notes |");
    lines.push("| --- | ---: | --- |");
    lines.push(`| **MacIDEA.app (Total Bundle)** | **${fmt(m.totalDiskMiB)}** | APFS physical \`du -sk\` (${m.totalDiskKiB} KiB) |`);
    lines.push(`| Main Binary (\`Contents/MacOS/MacIDEA\`) | ${fmt(m.mainBinaryDiskMiB)} | Apparent ${fmt(m.mainBinaryApparentMiB)} MiB (statically links \`libmacidea_core.a\`) |`);
    if (m.rustCoreLibrary) {
      lines.push(
        `| Standalone \`libmacidea_core\` (Release) | ${fmt(m.rustCoreLibrary.dylibMiB)} | \`.dylib\` ${fmt(m.rustCoreLibrary.dylibMiB)} MiB · \`.a\` ${fmt(m.rustCoreLibrary.staticLibMiB)} MiB |`,
      );
    }
    for (const helper of m.helpers) {
      lines.push(`| Helper: \`${helper.name}\` | ${fmt(helper.diskMiB)} | Apparent ${fmt(helper.apparentMiB)} MiB |`);
    }
    for (const fw of m.frameworks) {
      lines.push(`| Framework: \`${fw.name}\` | ${fmt(fw.diskMiB)} | Auto-update framework |`);
    }
    lines.push(
      `| Official Plugins (${m.officialPlugins.totalCount} total) | ${fmt(m.officialPlugins.totalDiskMiB)} | ${m.officialPlugins.nativeCount} native bundles, ${m.officialPlugins.languagePackCount} language pack, ${m.officialPlugins.declarativeSyntaxCount} declarative syntax packs |`,
    );
    if (df.referenceIde) {
      const r = df.referenceIde;
      lines.push(
        `| **Reference IDE: ${r.name}.app v${r.version || "?"}** | **${fmt(r.totalDiskMiB)}** | **${fmt(df.ratios.bundleDiskRatioRefOverMacIDEA)}x** MacIDEA (\`plugins/\` ${fmt(r.pluginsDiskMiB)} MiB, \`jbr/\` ${fmt(r.jbrDiskMiB)} MiB, \`lib/\` ${fmt(r.libDiskMiB)} MiB) |`,
      );
    }
    lines.push("");

    if (m.officialPlugins.items.length > 0) {
      lines.push("### Official Plugins Disk Breakdown");
      lines.push("");
      lines.push("| Plugin ID | Type | Disk Size | Embedded Sidecars |");
      lines.push("| --- | --- | ---: | --- |");
      const nativeAndLang = m.officialPlugins.items.filter((p) => p.kind !== "declarative-syntax");
      const syntaxPacks = m.officialPlugins.items.filter((p) => p.kind === "declarative-syntax");
      for (const p of nativeAndLang) {
        const sc = p.sidecars?.length
          ? p.sidecars.map((s) => `\`${s.name}\` (${s.diskMiB} MiB)`).join(", ")
          : "—";
        const sz = p.diskKiB >= 1024 ? `${p.diskMiB} MiB` : `${p.diskKiB} KiB`;
        lines.push(`| \`${p.id}\` | ${p.kind} | ${sz} | ${sc} |`);
      }
      if (syntaxPacks.length > 0) {
        const syntaxTotalKiB = syntaxPacks.reduce((acc, p) => acc + (p.diskKiB || 0), 0);
        lines.push(
          `| ${syntaxPacks.length} Declarative Syntax Packs (JSON-only) | declarative-syntax | ${syntaxTotalKiB} KiB (${kibToMiB(syntaxTotalKiB, 3)} MiB) | — |`,
        );
      }
      lines.push("");
    }

    lines.push("### Host Persistent Cache & App Support Footprint");
    lines.push("");
    lines.push("| Product | Caches (MiB) | Application Support / Logs (MiB) | Total Disk (MiB) | Workspace Index Disk Delta |");
    lines.push("| --- | ---: | ---: | ---: | --- |");
    const ms = df.hostPersistentStorage.macidea;
    const supportLogsMiB = ms.supportAndLogsMiB ?? ms.totalDiskMiB;
    const projectDeltas = (report.projects || [])
      .map((p) => p.metrics?.workspaceDiskDeltaBytes)
      .filter((v) => typeof v === "number" && Number.isFinite(v));
    const maxWorkspaceDeltaBytes = projectDeltas.length > 0 ? Math.max(...projectDeltas) : null;
    const deltaCell =
      maxWorkspaceDeltaBytes === null
        ? "—"
        : maxWorkspaceDeltaBytes === 0
          ? "**0 B** (verified across all measured projects)"
          : `**${maxWorkspaceDeltaBytes} B** max delta across measured projects`;
    lines.push(
      `| **MacIDEA** | ${fmt(ms.cachesMiB ?? 0)} | ${fmt(supportLogsMiB)} | **${fmt(ms.totalDiskMiB)}** | ${deltaCell} |`,
    );
    if (df.hostPersistentStorage.referenceIde) {
      const rs = df.hostPersistentStorage.referenceIde;
      lines.push(
        `| **${rs.productPrefix} (Reference IDE)** | ${fmt(rs.cachesDiskMiB)} | ${fmt(rs.applicationSupportDiskMiB)} | **${fmt(rs.totalDiskMiB)}** | Persistent JVM index & JCEF caches |`,
      );
    }
    lines.push("");
  }

  // 2. Project Tier Matrix & Rust Core Benchmarks
  lines.push("## 2. Project Tier Matrix & Rust Core Integration Benchmarks");
  lines.push("");
  if (report.realOssReposSkipped) {
    lines.push("> [!NOTE] Real large OSS repositories (`--repos-dir`) were not present on this host; only deterministic synthetic tiers were measured.");
    lines.push("");
  }
  lines.push("### 2.1 Indexing, Snapshot & Symbol Extraction (Latency + CPU + Physical Memory)");
  lines.push("");
  lines.push("| Project | Tier / Lang | Origin | Files | Size (MiB) | LOC | Snapshot (ms) | Index Warm (ms) | Index CPU (ms) | Symbols | Postings | Peak Phys (MiB) | Disk Delta |");
  lines.push("| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |");
  for (const proj of report.projects || []) {
    const m = proj.metrics;
    const ws = m.workspaceStats;
    lines.push(
      `| \`${proj.name}\` | ${proj.tier} / ${proj.language} | ${proj.origin} | ${ws.fileCount} | ${fmt(ws.totalMiB)} | ${ws.totalLoc} | ${fmt(m.snapshot.wallMs)} | ${fmt(m.indexWarm.wallMs)} | ${fmt(m.indexWarm.totalCpuMs)} | ${fmt(m.indexWarm.symbolCount)} | ${fmt(m.indexWarm.postingCount)} | ${fmt(m.processTotals.peakPhysFootprintMiB)} | ${m.workspaceDiskDeltaBytes} B |`,
    );
  }
  lines.push("");

  lines.push("### 2.2 Warm Search, Search Everywhere & Document Symbols (`p50` / `p95` ms)");
  lines.push("");
  lines.push("| Project | Text Search p50 / p95 (ms) | Matches | SearchEverywhere(Sym) p50 / p95 (ms) | Sym/Type Hits | SearchEverywhere(File) p50 / p95 (ms) | DocSymbols 50-file Total / Per-File p50 (ms) | Invalidate Reclaim (MiB) |");
  lines.push("| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |");
  for (const proj of report.projects || []) {
    const m = proj.metrics;
    const symHits = m.searchEverywhereSymbol.matches.symbolOrType ?? m.searchEverywhereSymbol.matches.symbol;
    lines.push(
      `| \`${proj.name}\` | ${fmt(m.textSearch.p50Ms)} / ${fmt(m.textSearch.p95Ms)} | ${m.textSearch.matches} | ${fmt(m.searchEverywhereSymbol.p50Ms)} / ${fmt(m.searchEverywhereSymbol.p95Ms)} | ${symHits} | ${fmt(m.searchEverywhereFile.p50Ms)} / ${fmt(m.searchEverywhereFile.p95Ms)} | ${fmt(m.documentSymbols.wallMs)} / ${fmt(m.documentSymbols.perFileP50Ms)} | ${fmt(m.indexInvalidate.reclaimedMiB)} |`,
    );
  }
  lines.push("");

  lines.push("### 2.3 Git Core Operations (Status, Paged Log, Filtered Log, Diff)");
  lines.push("");
  lines.push("| Project | Commits (Shallow?) | `git.status` p50 (ms) | `git.historyPage` p50 (ms) | Filtered Log p50 (ms) | `git.diff` p50 (ms) | Git Diff Rows | Total Child CPU (ms) |");
  lines.push("| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |");
  const gitRows = [...(report.projects || []), ...(report.deepGit ? [report.deepGit] : [])];
  for (const proj of gitRows) {
    const g = proj.metrics?.git;
    if (!g) continue;
    const depthLabel = `${fmt(g.commitCount)}${g.isShallow ? " (shallow)" : ""}`;
    lines.push(
      `| \`${proj.name}\` | ${depthLabel} | ${fmt(g.status?.p50Ms)} | ${fmt(g.historyPaged?.p50Ms)} (${g.historyPaged?.commitsReturned}c${g.historyPaged?.page2P50Ms !== null ? `, p2=${g.historyPaged.page2P50Ms}ms` : ""}) | ${fmt(g.historyFiltered?.p50Ms)} (${g.historyFiltered?.commitsReturned}c) | ${fmt(g.diff?.p50Ms)} | ${fmt(g.diff?.rows)} | ${fmt(proj.metrics?.processTotals?.totalChildCpuMs)} |`,
    );
  }
  lines.push("");

  // 3. Large-File Virtualized Engine
  if (report.largeFileVdoc) {
    const v = report.largeFileVdoc;
    lines.push("## 3. Large-File Virtualized Document Engine (`macidea_vdoc_*`)");
    lines.push("");
    const tierNote = v.fileMiB >= 20 ? ">=20 MiB virtualized tier" : "custom fixture size";
    lines.push(`Generated deterministic **${v.fileMiB} MiB** (${v.lineCount.toLocaleString()} lines) UTF-8 file (${tierNote}):`);
    lines.push("");
    lines.push("| Operation | Latency (ms) | CPU (ms) | Phys Footprint Delta / After (MiB) | Details |");
    lines.push("| --- | ---: | ---: | ---: | --- |");
    lines.push(`| \`macidea_vdoc_open\` (mmap + SIMD newline index) | ${fmt(v.open.wallMs)} | ${fmt(v.open.cpuMs)} | +${fmt(v.open.physDeltaMiB)} / ${fmt(v.open.physAfterMiB)} | Sparse line checkpoints (stride 64) |`);
    lines.push(`| \`macidea_vdoc_read_lines\` (120 lines @ 0%/50%/99%) | p50 ${fmt(v.readLines.p50Ms)} / p95 ${fmt(v.readLines.p95Ms)} | ${fmt(v.readLines.cpuMs)} | ${fmt(v.readLines.physAfterMiB)} | ${v.readLines.samples} viewport reads |`);
    lines.push(`| \`macidea_vdoc_find\` (case-sensitive \`memmem\`) | p50 ${fmt(v.find.caseSensitiveP50Ms)} / p95 ${fmt(v.find.caseSensitiveP95Ms)} | ${fmt(v.find.cpuMs)} | ${fmt(v.find.physAfterMiB)} | ${v.find.caseSensitiveMatches} matches across ${v.fileMiB} MiB |`);
    lines.push(`| \`macidea_vdoc_find\` (case-insensitive streaming) | p50 ${fmt(v.find.caseInsensitiveP50Ms)} / p95 ${fmt(v.find.caseInsensitiveP95Ms)} | (combined) | ${fmt(v.find.physAfterMiB)} | ${v.find.caseInsensitiveMatches} matches across ${v.fileMiB} MiB |`);
    lines.push(`| \`macidea_vdoc_close\` (unmap & release) | ${fmt(v.close.wallMs)} | — | ${fmt(v.close.physAfterMiB)} (reclaimed ${fmt(v.close.reclaimedMiB)}) | Peak ${fmt(v.close.peakPhysMiB)} MiB |`);
    lines.push("");
  }

  // 4. Database Sidecar
  if (report.databaseSidecar) {
    const db = report.databaseSidecar;
    lines.push("## 4. Database Sidecar (`macidea-db-sidecar`) SQLite Integration");
    lines.push("");
    lines.push(`1,000-row SQLite aggregate query (${db.iterations} iterations):`);
    lines.push("");
    lines.push("| Mode | p50 (ms) | p95 (ms) | First Query (ms) | Phys Footprint (MiB) | RSS (MiB) | Speedup |");
    lines.push("| --- | ---: | ---: | ---: | ---: | ---: | ---: |");
    lines.push(`| One-shot CLI spawn | ${fmt(db.oneShot.p50Ms)} | ${fmt(db.oneShot.p95Ms)} | — | — | — | 1.00x |`);
    lines.push(`| Persistent \`--serve\` NDJSON | **${fmt(db.serveNdjson.warmP50Ms)}** | ${fmt(db.serveNdjson.warmP95Ms)} | ${fmt(db.serveNdjson.firstQueryMs)} | ${fmt(db.serveNdjson.physFootprintMiB)} | ${fmt(db.serveNdjson.rssMiB)} | **${fmt(db.speedupFactor)}x** |`);
    lines.push("");
  }

  // 5. Real App Launch & Reference IDE Runtime Footprint
  lines.push("## 5. Real App Launch & Runtime System Resource Footprint");
  lines.push("");
  if (report.ideLaunch?.skipped) {
    lines.push(`> [!NOTE] GUI IDE launch benchmark skipped (${report.ideLaunch.reason}).`);
    lines.push("");
  } else if (report.ideLaunch?.macideaRuns?.length > 0) {
    lines.push("### 5.1 Isolated MacIDEA.app Launch Matrix (Cold & Warm)");
    lines.push("");
    lines.push("| Scenario | Ready (ms) | Wall-to-Ready (ms) | Ready Phys (MiB) | Settled Phys (MiB) | Peak Phys (MiB) | Settled RSS (MiB) | Tree Procs | Startup+Settle CPU (ms) | Settled CPU (%) | Disk R / W (MiB) | `appmodel.relay` Max (ms) |");
    lines.push("| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |");
    for (const run of report.ideLaunch.macideaRuns) {
      if (!run.ok) {
        lines.push(`| \`${run.scenario}\` | FAILED: ${run.error} | — | — | — | — | — | — | — | — | — | — |`);
        continue;
      }
      const relayMax = run.signposts?.["appmodel.relay"]?.maxMs ?? null;
      lines.push(
        `| \`${run.scenario}\` | ${fmt(run.readyElapsedMs)} | ${fmt(run.wallToReadyMs)} | ${fmt(run.readyPhysFootprintMiB)} | **${fmt(run.settledTreePhysFootprintMiB)}** | ${fmt(run.peakTreePhysFootprintMiB)} | ${fmt(run.settledTreeRssMiB)} | ${fmt(run.treeProcessCount)} | ${fmt(run.startupAndSettleCpuMs)} | ${fmt(run.settledIntervalCpuPct)}% | ${fmt(run.diskReadMiB)} / ${fmt(run.diskWriteMiB)} | ${fmt(relayMax)} |`,
      );
    }
    lines.push("");
  }

  if (report.ideLaunch?.referenceIde) {
    const ref = report.ideLaunch.referenceIde;
    lines.push(`### 5.2 Reference IDE Runtime Observation (${ref.name} v${ref.version || "?"})`);
    lines.push("");
    lines.push(`- **Mode**: \`${ref.mode}\``);
    if (ref.note) lines.push(`- **Honesty note**: ${ref.note}`);
    if (ref.treePhysFootprintMiB !== undefined) {
      lines.push(
        `- **Process Tree**: ${ref.treeProcessCount} processes · **Tree Physical Footprint**: **${fmt(ref.treePhysFootprintMiB)} MiB** (Root: ${fmt(ref.rootPhysFootprintMiB)} MiB, Peak Root: ${fmt(ref.rootPeakPhysFootprintMiB)} MiB) · **Tree RSS**: ${fmt(ref.treeRssMiB)} MiB · **Interval CPU**: ${fmt(ref.intervalCpuPct)}%`,
      );
      if (ref.childProcesses?.length > 0) {
        const childSummary = ref.childProcesses
          .map((c) => `${c.program} (${fmt(c.physFootprintMiB)} MiB phys)`)
          .join(", ");
        lines.push(`- **Helper / Child Processes**: ${childSummary}`);
      }
    }
    lines.push("");
  }

  // 6. Swift -O FFI ABI v1/v2, Startup Security & Persistent Sidecars
  if (report.swiftFfi) {
    renderSwiftFfiSection(lines, report.swiftFfi, "## 6.");
  }

  return `${lines.join("\n")}\n`;
}

// ============================================================================
// Main Orchestrator
// ============================================================================

async function main() {
  const args = process.argv.slice(2);
  const suite = args.indexOf("--suite");
  if (suite !== -1) {
    const [, name] = args.splice(suite, 2);
    if (name !== "multi-project-e2e") throw new Error("Unknown benchmark suite: " + name);
    const multiProject = await import("./bench-multi-project-e2e.mjs");
    return multiProject.main(args.map(arg => arg === "--skip-ide-launch" ? "--skip-app-launch" : arg));
  }
  for (const signal of ["SIGINT", "SIGTERM"]) {
    process.on(signal, () => {
      console.error(`\n[bench] Received ${signal}; tearing down spawned processes and temp artifacts...`);
      runAllCleanupsSync();
      process.exit(signal === "SIGINT" ? 130 : 143);
    });
  }
  const options = parseArgs(args);
  if (options.help) {
    process.stdout.write(usage());
    return;
  }

  // Pure comparison mode (--compare-only <current.json> <baseline.json>)
  if (options.compareOnly) {
    const currentReport = JSON.parse(readFileSync(options.compareOnly.current, "utf8"));
    const baselineReport = JSON.parse(readFileSync(options.compareOnly.baseline, "utf8"));
    const comparison = compareReports(currentReport, baselineReport, options.regressionThresholdPct);
    const merged = { ...currentReport, comparison };
    if (options.jsonOut) {
      mkdirSync(path.dirname(options.jsonOut), { recursive: true });
      writeFileSync(options.jsonOut, `${JSON.stringify(merged, null, 2)}\n`);
    }
    const md = renderMarkdownReport(merged);
    if (options.markdownOut) {
      mkdirSync(path.dirname(options.markdownOut), { recursive: true });
      writeFileSync(options.markdownOut, md);
    } else {
      process.stdout.write(md);
    }
    if (comparison.incompatibleConfigReasons.length > 0) {
      console.error(
        `[bench] Incompatible benchmark config: ${comparison.incompatibleConfigReasons.join("; ")}`,
      );
    }
    if (comparison.missingCount > 0) {
      console.error(
        `[bench] Missing baseline coverage: ${comparison.missingCount} baseline metric(s) absent from current report.`,
      );
    }
    if (options.failOnRegression && comparison.failed) {
      console.error(
        `[bench] Regression gate failed (regressions=${comparison.regressionCount}, missing=${comparison.missingCount}, configErrors=${comparison.incompatibleConfigReasons.length}).`,
      );
      process.exitCode = 1;
    }
    return;
  }

  if (options.comparePath && !existsSync(options.comparePath)) {
    throw new Error(`--compare baseline file does not exist: ${options.comparePath}`);
  }

  const repoContext = resolveRepoContext();
  const coreLibPath = resolveCoreLib(options, repoContext);
  const appPath = resolveAppBundle(options, repoContext);
  const reposDir = resolveReposDir(options, repoContext);
  const refIdePath = resolveReferenceIde(options);
  const dbSidecarPath = resolveDbSidecar(appPath, repoContext);
  const httpSidecarPath = resolveHttpSidecar(appPath, repoContext);

  const tempDir = mkdtempSync(path.join(os.tmpdir(), "macidea-integration-bench-"));
  registerCleanup(() => rmSync(tempDir, { recursive: true, force: true }));

  const coreRunnerPath = path.join(tempDir, "core_runner.py");
  const vdocRunnerPath = path.join(tempDir, "vdoc_runner.py");
  const dbRunnerPath = path.join(tempDir, "db_runner.py");
  const samplerRunnerPath = path.join(tempDir, "proc_sampler.py");
  writeFileSync(coreRunnerPath, CORE_PROJECT_RUNNER_PY, "utf8");
  writeFileSync(vdocRunnerPath, LARGE_FILE_VDOC_RUNNER_PY, "utf8");
  writeFileSync(dbRunnerPath, DB_SIDECAR_RUNNER_PY, "utf8");
  writeFileSync(samplerRunnerPath, PROCESS_TREE_SAMPLER_PY, "utf8");

  const host = collectHostFingerprint(repoContext, appPath, coreLibPath);
  console.error(`[bench] Host: ${host.hardware.cpuBrand} (${host.hardware.logicalCores}c / ${host.hardware.memoryGiB} GiB)`);
  console.error(`[bench] Core lib: ${coreLibPath}`);
  console.error(`[bench] App bundle: ${appPath || "not found"}`);
  console.error(`[bench] Real OSS repos dir: ${reposDir || "none (skipping real OSS repos)"}`);

  // 1. Disk & Bundle Footprint
  console.error("[bench] Step 1/6: Measuring disk, app bundle & cache footprints...");
  const diskFootprint = measureAppAndDiskFootprint(appPath, coreLibPath, refIdePath, repoContext);

  // 2. Build Project Tier Matrix
  console.error("[bench] Step 2/6: Preparing project tier matrix (Small / Medium / Large)...");
  const fixturesRoot = path.join(tempDir, "fixtures");
  mkdirSync(fixturesRoot, { recursive: true });
  const tierSet = new Set(options.tiers);
  const projectSpecs = [];

  if (tierSet.has("small")) {
    projectSpecs.push(
      generateSyntheticFixture(fixturesRoot, {
        id: "small-go",
        name: "small-go",
        tier: "small",
        language: "go",
        packages: 15,
        filesPerPackage: 2,
        commits: 15,
        queries: { textQuery: "macidea_bench_needle_0", symbolQuery: "OrderEngine00Unit00", fileQuery: "unit_00.go", historyFilterTerm: "perf(module-" },
      }),
      generateSyntheticFixture(fixturesRoot, {
        id: "small-rust",
        name: "small-rust",
        tier: "small",
        language: "rust",
        packages: 15,
        filesPerPackage: 2,
        commits: 15,
        queries: { textQuery: "macidea_bench_needle_0", symbolQuery: "TelemetryEngine00Unit00", fileQuery: "unit_00.rs", historyFilterTerm: "perf(module-" },
      }),
      generateSyntheticFixture(fixturesRoot, {
        id: "small-python",
        name: "small-python",
        tier: "small",
        language: "python",
        packages: 15,
        filesPerPackage: 2,
        commits: 15,
        queries: { textQuery: "macidea_bench_needle_0", symbolQuery: "PipelineWorker00Unit00", fileQuery: "unit_00.py", historyFilterTerm: "perf(module-" },
      }),
    );
  }

  if (tierSet.has("medium")) {
    projectSpecs.push(
      generateSyntheticFixture(fixturesRoot, {
        id: "medium-go",
        name: "medium-go",
        tier: "medium",
        language: "go",
        packages: 20,
        filesPerPackage: 20,
        commits: 40,
        queries: { textQuery: "macidea_bench_needle_10", symbolQuery: "OrderEngine10Unit10", fileQuery: "unit_10.go", historyFilterTerm: "perf(module-" },
      }),
      generateSyntheticFixture(fixturesRoot, {
        id: "medium-rust",
        name: "medium-rust",
        tier: "medium",
        language: "rust",
        packages: 20,
        filesPerPackage: 20,
        commits: 40,
        queries: { textQuery: "macidea_bench_needle_10", symbolQuery: "TelemetryEngine10Unit10", fileQuery: "unit_10.rs", historyFilterTerm: "perf(module-" },
      }),
      generateSyntheticFixture(fixturesRoot, {
        id: "medium-python",
        name: "medium-python",
        tier: "medium",
        language: "python",
        packages: 20,
        filesPerPackage: 20,
        commits: 40,
        queries: { textQuery: "macidea_bench_needle_10", symbolQuery: "PipelineWorker10Unit10", fileQuery: "unit_10.py", historyFilterTerm: "perf(module-" },
      }),
    );
  }

  let realOssReposSkipped = false;
  if (tierSet.has("large")) {
    const ossRepos = discoverRealOssRepos(reposDir);
    if (ossRepos.length === 0) {
      realOssReposSkipped = true;
    } else {
      projectSpecs.push(...ossRepos);
    }
    const largeSyntheticFallbacks = [
      {
        language: "go",
        id: "large-go-synth",
        name: "large-go-synth",
        tier: "large",
        packages: 40,
        filesPerPackage: 30,
        commits: 60,
        queries: { textQuery: "macidea_bench_needle_20", symbolQuery: "OrderEngine20Unit15", fileQuery: "unit_15.go", historyFilterTerm: "perf(module-" },
      },
      {
        language: "rust",
        id: "large-rust-synth",
        name: "large-rust-synth",
        tier: "large",
        packages: 40,
        filesPerPackage: 30,
        commits: 60,
        queries: { textQuery: "macidea_bench_needle_20", symbolQuery: "TelemetryEngine20Unit15", fileQuery: "unit_15.rs", historyFilterTerm: "perf(module-" },
      },
      {
        language: "python",
        id: "large-python-synth",
        name: "large-python-synth",
        tier: "large",
        packages: 40,
        filesPerPackage: 30,
        commits: 60,
        queries: { textQuery: "macidea_bench_needle_20", symbolQuery: "PipelineWorker20Unit15", fileQuery: "unit_15.py", historyFilterTerm: "perf(module-" },
      },
    ];
    for (const fallback of largeSyntheticFallbacks) {
      if (!ossRepos.some((r) => r.language === fallback.language)) {
        projectSpecs.push(generateSyntheticFixture(fixturesRoot, fallback));
      }
    }
  }

  // 3. Run Rust Core integration benchmarks in isolated processes
  console.error(`[bench] Step 3/6: Running Rust Core benchmarks across ${projectSpecs.length} projects...`);
  const projects = [];
  for (const spec of projectSpecs) {
    console.error(`[bench]   -> ${spec.name} (${spec.tier}/${spec.language}, ${spec.origin})...`);
    const metrics = await runPythonJson(
      coreRunnerPath,
      {
        coreLib: coreLibPath,
        root: spec.root,
        language: spec.language,
        iterations: options.iterations,
        gitIterations: options.gitIterations,
        queries: spec.queries,
      },
      240_000,
    );
    projects.push({
      id: spec.id,
      name: spec.name,
      tier: spec.tier,
      language: spec.language,
      origin: spec.origin,
      gitHeadShort: spec.gitHeadShort || null,
      metrics,
    });
  }

  // Deep 1,000-commit Git history benchmark
  console.error("[bench]   -> deep-git-1000 (1,000-commit history paging + backend filtering)...");
  const deepGitSpec = generateDeepGitFixture(fixturesRoot, 1000);
  const deepGitMetrics = await runPythonJson(
    coreRunnerPath,
    {
      coreLib: coreLibPath,
      root: deepGitSpec.root,
      language: deepGitSpec.language,
      iterations: options.iterations,
      gitIterations: options.gitIterations,
      queries: deepGitSpec.queries,
    },
    180_000,
  );
  const deepGit = {
    id: deepGitSpec.id,
    name: deepGitSpec.name,
    tier: deepGitSpec.tier,
    language: deepGitSpec.language,
    origin: deepGitSpec.origin,
    metrics: deepGitMetrics,
  };

  // 4. Large-File Virtualized Engine Benchmark
  console.error(`[bench] Step 4/6: Running large-file virtualized engine (${options.largeFileMiB} MiB)...`);
  const largeFilePath = path.join(tempDir, `virtualized-${options.largeFileMiB}mib.log`);
  generateLargeTextFile(largeFilePath, options.largeFileMiB);
  const largeFileVdoc = await runPythonJson(
    vdocRunnerPath,
    {
      coreLib: coreLibPath,
      filePath: largeFilePath,
      iterations: options.iterations,
    },
    120_000,
  );

  // 5. Database Sidecar SQLite Integration Benchmark
  let databaseSidecar = null;
  if (dbSidecarPath && existsSync(dbSidecarPath)) {
    console.error("[bench] Step 5/6: Benchmarking macidea-db-sidecar (SQLite one-shot vs --serve)...");
    const sqlitePath = path.join(tempDir, "bench-db.sqlite");
    databaseSidecar = await runPythonJson(
      dbRunnerPath,
      {
        sidecar: dbSidecarPath,
        dbPath: sqlitePath,
        iterations: options.iterations,
      },
      120_000,
    );
  } else {
    console.error("[bench] Step 5/6: Skipping macidea-db-sidecar benchmark (binary not found).");
  }

  // 5b. Swift -O FFI ABI v1/v2, Startup Security & Persistent Sidecars (--serve)
  let swiftFfi = null;
  if (options.skipSwiftFfi) {
    swiftFfi = { skipped: true, reason: "--skip-swift-ffi flag set" };
    console.error("[bench] Step 5b/6: Skipping Swift -O FFI v2 / sidecar suite (--skip-swift-ffi).");
  } else {
    console.error("[bench] Step 5b/6: Running Swift -O FFI ABI v1/v2, Security & DB/HTTP --serve suite...");
    swiftFfi = await runSwiftFfiBenchmark({
      repoContext,
      appPath,
      dbSidecarPath,
      httpSidecarPath,
      explicitCoreLibPath: options.coreLibPath,
      tempDir,
    });
  }

  // 6. Real App Launch & Reference IDE Observation
  const ideLaunch = {
    skipped: false,
    reason: null,
    macideaRuns: [],
    referenceIde: null,
  };

  if (options.skipIdeLaunch) {
    ideLaunch.skipped = true;
    ideLaunch.reason = "--skip-ide-launch flag set";
    console.error("[bench] Step 6/6: Skipping GUI IDE launch (--skip-ide-launch).");
  } else if (!appPath || !existsSync(appPath)) {
    ideLaunch.skipped = true;
    ideLaunch.reason = "MacIDEA.app bundle not found";
    console.error("[bench] Step 6/6: Skipping GUI IDE launch (MacIDEA.app not found).");
  } else {
    console.error("[bench] Step 6/6: Running isolated MacIDEA.app launch benchmarks...");
    const isolatedBundleId = `app.macidea.bench.${process.pid}`;
    const isolatedApp = prepareIsolatedMacIDEAApp(appPath, tempDir, isolatedBundleId);
    const isolatedHome = path.join(tempDir, "isolated-home");
    resetIsolatedHome(isolatedHome);
    const smallGoSpec = projectSpecs.find((s) => s.id === "small-go") || null;
    const mediumGoSpec = projectSpecs.find((s) => s.id === "medium-go") || null;
    const largeTargetSpec =
      projectSpecs.find((s) => s.name === "hugo") ||
      projectSpecs.find((s) => s.tier === "large") ||
      null;

    const launchPlan = [
      { scenarioLabel: "welcome-idle", projectDir: null },
      ...(smallGoSpec
        ? [
            { scenarioLabel: "small-go-cold", projectDir: smallGoSpec.root },
            { scenarioLabel: "small-go-warm", projectDir: smallGoSpec.root },
          ]
        : []),
      ...(!smallGoSpec && !largeTargetSpec && mediumGoSpec
        ? [
            { scenarioLabel: "medium-go-cold", projectDir: mediumGoSpec.root },
            { scenarioLabel: "medium-go-warm", projectDir: mediumGoSpec.root },
          ]
        : []),
      ...(largeTargetSpec
        ? [
            { scenarioLabel: `large-${largeTargetSpec.name}-cold`, projectDir: largeTargetSpec.root },
            { scenarioLabel: `large-${largeTargetSpec.name}-warm`, projectDir: largeTargetSpec.root },
          ]
        : []),
    ];

    for (const item of launchPlan) {
      if (item.scenarioLabel === "welcome-idle" || item.scenarioLabel.endsWith("-cold")) {
        resetIsolatedHome(isolatedHome);
        spawnSync("/usr/bin/defaults", ["delete", isolatedBundleId], { stdio: "ignore", timeout: 5_000 });
      }
      console.error(`[bench]   -> Launching MacIDEA [${item.scenarioLabel}]...`);
      const runResult = await runSingleMacIDEALaunch({
        appBundlePath: isolatedApp,
        isolatedHome,
        projectDir: item.projectDir,
        scenarioLabel: item.scenarioLabel,
        sampleSeconds: options.sampleSeconds,
        samplerScriptPath: samplerRunnerPath,
      });
      ideLaunch.macideaRuns.push(runResult);
    }
  }

  if (refIdePath) {
    console.error(`[bench]   -> Observing reference IDE (${path.basename(refIdePath)})...`);
    const sampleProj = projectSpecs.find((s) => s.name === "hugo")?.root || projectSpecs[0]?.root || null;
    ideLaunch.referenceIde = await observeReferenceIde(refIdePath, samplerRunnerPath, options, sampleProj);
  }

  host.loadAvgEnd = os.loadavg().map((v) => round(v, 2));

  const report = {
    schemaVersion: SCHEMA_VERSION,
    benchmark: BENCHMARK_NAME,
    config: {
      tiers: options.tiers,
      iterations: options.iterations,
      gitIterations: options.gitIterations,
      largeFileMiB: options.largeFileMiB,
      sampleSeconds: options.sampleSeconds,
      skipSwiftFfi: options.skipSwiftFfi,
      skipIdeLaunch: options.skipIdeLaunch,
      includeReferenceIde: options.includeReferenceIde,
      regressionThresholdPct: options.regressionThresholdPct,
    },
    host,
    diskFootprint,
    realOssReposSkipped,
    projects,
    deepGit,
    largeFileVdoc,
    databaseSidecar,
    swiftFfi,
    ideLaunch,
    comparison: null,
  };

  if (options.comparePath) {
    const baselineReport = JSON.parse(readFileSync(options.comparePath, "utf8"));
    report.comparison = compareReports(report, baselineReport, options.regressionThresholdPct);
  }

  if (options.jsonOut) {
    mkdirSync(path.dirname(options.jsonOut), { recursive: true });
    writeFileSync(options.jsonOut, `${JSON.stringify(report, null, 2)}\n`, "utf8");
    console.error(`[bench] Wrote JSON report: ${options.jsonOut}`);
  }

  const markdown = renderMarkdownReport(report);
  if (options.markdownOut) {
    mkdirSync(path.dirname(options.markdownOut), { recursive: true });
    writeFileSync(options.markdownOut, markdown, "utf8");
    console.error(`[bench] Wrote Markdown report: ${options.markdownOut}`);
  } else {
    process.stdout.write(markdown);
  }

  if (report.comparison) {
    if (report.comparison.incompatibleConfigReasons.length > 0) {
      console.error(
        `[bench] Incompatible benchmark config: ${report.comparison.incompatibleConfigReasons.join("; ")}`,
      );
    }
    if (report.comparison.missingCount > 0) {
      console.error(
        `[bench] Missing baseline coverage: ${report.comparison.missingCount} baseline metric(s) absent from current report.`,
      );
    }
    if (options.failOnRegression && report.comparison.failed) {
      console.error(
        `[bench] Regression gate failed (regressions=${report.comparison.regressionCount}, missing=${report.comparison.missingCount}, configErrors=${report.comparison.incompatibleConfigReasons.length}).`,
      );
      process.exitCode = 1;
    }
  }
}

try {
  await main();
} catch (error) {
  console.error(`[bench] Error: ${error instanceof Error ? error.stack || error.message : String(error)}`);
  process.exitCode = 1;
} finally {
  runAllCleanupsSync();
}
