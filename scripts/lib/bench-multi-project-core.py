"""Measure the packaged Rust C ABI with a monotonic clock and an isolated disk cache."""
import ctypes
import gzip
import json
import os
import signal
import socket
import sys
import threading
import time
from html.parser import HTMLParser
from pathlib import Path


class CodeText(HTMLParser):
    """Recover textContent inside exactly one fenced code element, decoding HTML entities."""

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.inside = False
        self.blocks = 0
        self.text = []

    def handle_starttag(self, tag, _attrs):
        if tag == "code":
            self.blocks += 1
            self.inside = True

    def handle_endtag(self, tag):
        if tag == "code":
            self.inside = False

    def handle_data(self, data):
        if self.inside:
            self.text.append(data)


class Core:
    def __init__(self, path):
        self.lib = ctypes.CDLL(path)
        self.lib.macidea_core_execute_json.argtypes = [ctypes.c_char_p]
        self.lib.macidea_core_execute_json.restype = ctypes.c_void_p
        self.lib.macidea_core_free_string.argtypes = [ctypes.c_void_p]
        self.lib.macidea_core_free_string.restype = None

    def call(self, command, payload):
        request = json.dumps({"id": "phase0", "command": command, "payload": payload}).encode()
        start = time.perf_counter_ns()
        pointer = self.lib.macidea_core_execute_json(request)
        elapsed = (time.perf_counter_ns() - start) / 1e6
        if not pointer:
            raise RuntimeError(f"{command} returned NULL")
        try:
            response = json.loads(ctypes.string_at(pointer))
        finally:
            self.lib.macidea_core_free_string(pointer)
        if not response["ok"]:
            raise RuntimeError(f'{command} failed: {response.get("error")}')
        return response["data"], elapsed


def measure_markdown(core, config):
    source = Path(config["minifiedMarkdown"]).read_text(encoding="utf-8")
    expected = source.removeprefix("```javascript\n").removesuffix("```\n")
    if len(expected.splitlines()) != 1 or len(expected.rstrip("\n").encode()) != 57 * 1024:
        raise ValueError("Invalid 57 KiB single-line JavaScript fixture")
    samples = []
    reference_html = None
    verbatim = True
    for i in range(config["warmup"] + config["iterations"]):
        data, elapsed = core.call("markdown.render", {"source": source})
        if i < config["warmup"]:
            continue
        samples.append(elapsed)
        rendered = data["html"]
        if rendered != reference_html:
            parser = CodeText()
            parser.feed(rendered)
            parser.close()
            verbatim = verbatim and parser.blocks == 1 and "".join(parser.text) == expected
            reference_html = rendered
    source_size = len(source.encode())
    html_size = len(reference_html.encode())
    return {"samplesMs": samples, "htmlInflationRatio": html_size / source_size, "verbatim": verbatim,
            "sourceBytes": source_size, "htmlBytes": html_size,
            "timingBoundary": "entry to return of macidea_core_execute_json(markdown.render); excludes Python JSON and fidelity checks"}


def measure_snapshot(core, spec, cache):
    cache.mkdir(mode=0o700)
    os.environ["MACIDEA_SEARCH_INDEX_CACHE_DIR"] = str(cache)
    stats, elapsed = core.call("workspace.searchIndex.warm", {"root": spec["root"]})
    # Production writes gzip on a background Rust thread with atomic rename. Keep the library/process
    # alive until a completed file appears. Missing snapshots have unknown size, including when the
    # production writer abandons an over-budget uncompressed payload.
    deadline = time.monotonic() + 30
    seen_temp = False
    result = {"repo": spec["name"], "origin": spec["origin"], "revision": spec.get("revision"),
              "indexStats": stats, "indexWarmMs": elapsed,
              "compressedLimitBytes": 32 << 20, "uncompressedLimitBytes": 64 << 20,
              "compressedBytes": None, "uncompressedBytes": None,
              "withinCompressedBound": None, "withinUncompressedBound": None}
    while True:
        entries = list(cache.iterdir())
        completed = [entry for entry in entries if entry.name.endswith(".idx.gz")]
        if completed:
            if len(completed) != 1:
                raise ValueError(f"Expected one committed snapshot in {cache}")
            snapshot = completed[0]
            compressed = snapshot.stat().st_size
            with gzip.open(snapshot, "rb") as stream:
                uncompressed = sum(len(chunk) for chunk in iter(lambda: stream.read(256 * 1024), b""))
            result.update(status="persisted", compressedBytes=compressed, uncompressedBytes=uncompressed,
                          withinCompressedBound=compressed <= result["compressedLimitBytes"],
                          withinUncompressedBound=uncompressed <= result["uncompressedLimitBytes"])
            return result
        has_temp = any(entry.name.endswith(".tmp") for entry in entries)
        if seen_temp and not has_temp:
            # Re-read after observing removal: rename can race the directory listing.
            if list(cache.glob("*.idx.gz")):
                continue
            return dict(result, status="not_persisted", detail="Writer removed its temporary file without publishing a snapshot")
        if time.monotonic() >= deadline:
            return dict(result, status="not_observed_within_deadline", waitSeconds=30)
        seen_temp |= has_temp
        time.sleep(0.025)


def slow_lsp_child():
    """Release a large didOpen body only after the observer checks the synchronous caller."""
    signal.alarm(10)
    reader = sys.stdin.buffer
    with socket.socket(socket.AF_UNIX) as control:
        control.settimeout(5)
        control.connect("h4.sock")
        while True:
            headers = {}
            for line in iter(reader.readline, b"\r\n"):
                if not line:
                    return
                key, value = line.split(b":", 1)
                headers[key.lower()] = value.strip()
            length = int(headers[b"content-length"])
            if length >= 1024 ** 2:
                control.sendall(b"P")
                if control.recv(1) != b"R":
                    return
            message = json.loads(reader.read(length))
            if message["method"] in ("initialize", "shutdown"):
                result = {"capabilities": {"textDocumentSync": 1}} if message["method"] == "initialize" else None
                response = json.dumps({"jsonrpc": "2.0", "id": message["id"],
                                       "result": result}).encode()
                sys.stdout.buffer.write(f"Content-Length: {len(response)}\r\n\r\n".encode() + response)
                sys.stdout.buffer.flush()
            elif message["method"] == "initialized":
                control.sendall(b"I")
            elif message["method"] == "textDocument/didOpen":
                control.sendall(b"D")
            elif message["method"] == "exit":
                return


def measure_slow_lsp(core, directory):
    """H-4 probes the real FFI and child pipe independently of GUI latency sampling."""
    document_bytes = 1024 ** 2
    with socket.socket(socket.AF_UNIX) as listener:
        # cwd is the harness's private directory. A relative address fits Darwin's sun_path.
        listener.bind("h4.sock")
        listener.listen(1)
        listener.settimeout(5)
        session, _ = core.call("lsp.startServer", {
            "providerId": "gopls", "executablePath": sys.executable,
            "arguments": ["-I", str(Path(__file__).resolve()), "--slow-lsp-child"],
            "rootUri": directory.as_uri(), "workingDirectory": str(directory),
            "cacheDirectory": str(directory / "lsp-cache"),
            "initializeTimeoutMilliseconds": 5000, "shutdownTimeoutMilliseconds": 1000})
        target = {"sessionId": session["sessionId"]}
        try:
            with listener.accept()[0] as channel:
                channel.settimeout(5)
                if channel.recv(1) != b"I":
                    raise ValueError("Slow reader did not initialize")
                finished = threading.Event()
                result = {}

                def sync():
                    try:
                        _, result["ffiMilliseconds"] = core.call("lsp.syncDocument", {
                            **target, "uri": (directory / "h4.go").as_uri(), "languageId": "go",
                            "text": "x" * document_bytes})
                    except Exception as error:
                        result["error"] = str(error)
                    finally:
                        finished.set()

                writer = threading.Thread(target=sync, daemon=True)
                writer.start()
                if channel.recv(1) != b"P":
                    raise ValueError("Slow reader never reached the large document header")
                pending = not finished.is_set()
                channel.sendall(b"R")
                if channel.recv(1) != b"D" or not finished.wait(5):
                    raise ValueError("LSP sync did not finish after the reader resumed")
                if "error" in result:
                    raise ValueError(result["error"])
                return {**result, "documentBytes": document_bytes, "callerPendingWhileBodyPaused": pending,
                        "completedAfterDrain": True, "boundary": "synchronous lsp.syncDocument C ABI and real child stdin"}
        finally:
            core.call("lsp.stopServer", target)
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline:
                events, _ = core.call("lsp.waitEvents", {**target, "timeoutMilliseconds": 250})
                if any(event.get("state") in ("stopped", "failed") for event in events["events"]):
                    break
            core.call("lsp.destroyServer", target)


def main():
    config_path = Path(sys.argv[1]).resolve()
    config = json.loads(config_path.read_text())
    core = Core(config["coreLib"])
    markdown = measure_markdown(core, config)
    snapshots = [measure_snapshot(core, repo, config_path.parent / f"snapshot-cache-{i}")
                 for i, repo in enumerate(config["snapshots"])]
    slow_lsp = measure_slow_lsp(core, config_path.parent)
    print(json.dumps({"markdown": markdown, "snapshots": snapshots, "slowReader": slow_lsp}, allow_nan=False))


if __name__ == "__main__":
    if sys.argv[1:] == ["--slow-lsp-child"]:
        slow_lsp_child()
    else:
        main()
