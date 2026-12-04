#!/usr/bin/env python3
"""Per-app PC data usage collector for MiFi Companion (Linux).

Runs `nethogs -t -d N` as root (the systemd unit supplies the privilege),
accumulates each program's upload/download rates into byte totals, and
writes a small JSON snapshot the Flutter app reads read-only.

Why nethogs: /proc/<pid>/net/dev is per network namespace, so every
process in the default namespace reports the same interface counters.
nethogs uses libpcap to attribute packets to processes, which is the
only practical way to answer "which app used the data" without building
a custom eBPF probe.

Output: /var/lib/mf935/pc_usage.json (world-readable, mode 0644)

JSON shape:
{
  "updated": "2026-12-02T18:00:00+01:00",
  "apps": {
    "firefox": {
      "rx": 123456789, "tx": 987654,
      "last": 1733162400,
      "days": {"2026-12-02": {"rx": 123, "tx": 45}}
    }
  },
  "live": [{"app": "firefox", "pid": 123, "sentKb": 1.2, "recvKb": 3.4}]
}
"""
import json
import os
import re
import signal
import subprocess
import sys
import tempfile
import threading
import time
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

OUT = "/var/lib/mf935/pc_usage.json"
INTERVAL = 5
KEEP_DAYS = 120
MAX_APPS = 200

# nethogs trace line: program/pid/uid<TAB>sent_kb_s<TAB>recv_kb_s
LINE_RE = re.compile(r"^(.*)/(\d+)/(\d+)\s+([0-9.]+)\s+([0-9.]+)\s*$")
CONNECTION_RE = re.compile(
    r"^\d{1,3}(?:\.\d{1,3}){3}:\d+-\d{1,3}(?:\.\d{1,3}){3}:\d+$"
)

state = {"apps": {}}


def now_iso():
    return datetime.now(timezone.utc).astimezone().isoformat(timespec="seconds")


def day_key():
    return datetime.now().strftime("%Y-%m-%d")


def load():
    try:
        with open(OUT, "r", encoding="utf-8") as f:
            data = json.load(f)
        if isinstance(data.get("apps"), dict):
            state["apps"] = data["apps"]
    except (OSError, ValueError):
        pass


def app_name(path):
    base = os.path.basename(path.strip())
    # nethogs sometimes reports a bare connection tuple when it cannot
    # name the process. That is not an app; keep it out of the ledger.
    if CONNECTION_RE.match(base):
        return "unknown"
    # nethogs reports Chrome helpers as "chrome --type=utility ...";
    # the process name is the first token. Keep one bucket per app.
    base = base.split(" ", 1)[0]
    return base if base and base != "unknown" else "unknown"


def accumulate(sample, dt):
    day = day_key()
    for path, _pid, _uid, sent, recv in sample:
        name = app_name(path)
        if name == "unknown":
            continue
        tx = float(sent) * 1024 * dt
        rx = float(recv) * 1024 * dt
        if rx <= 0 and tx <= 0:
            continue
        rec = state["apps"].setdefault(
            name, {"rx": 0, "tx": 0, "last": 0, "days": {}}
        )
        rec["rx"] += int(rx)
        rec["tx"] += int(tx)
        rec["last"] = time.time()
        d = rec["days"].setdefault(day, {"rx": 0, "tx": 0})
        d["rx"] += int(rx)
        d["tx"] += int(tx)


def prune():
    for rec in state["apps"].values():
        days = rec.get("days", {})
        if len(days) > KEEP_DAYS:
            for k in sorted(days)[:-KEEP_DAYS]:
                days.pop(k, None)
    if len(state["apps"]) > MAX_APPS:
        ranked = sorted(
            state["apps"].items(),
            key=lambda kv: kv[1].get("rx", 0) + kv[1].get("tx", 0),
            reverse=True,
        )
        state["apps"] = dict(ranked[:MAX_APPS])


def write(sample):
    state["live"] = [
        {
            "app": app_name(p),
            "pid": int(pid),
            "sentKb": float(sent),
            "recvKb": float(recv),
        }
        for p, pid, _uid, sent, recv in sample
        if app_name(p) != "unknown"
    ]
    state["updated"] = now_iso()
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    fd, tmp = tempfile.mkstemp(
        dir=os.path.dirname(OUT), prefix=".pc_usage.", suffix=".tmp"
    )
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(state, f, separators=(",", ":"))
        os.chmod(tmp, 0o644)
        os.replace(tmp, OUT)
    except OSError:
        try:
            os.unlink(tmp)
        except OSError:
            pass


def serve_http():
    """Serve the JSON snapshot to the phone on the same Wi-Fi."""

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path == "/health":
                body = b'{"ok":true,"app":"mf935-pc-usage","version":1}'
                self.send_response(200)
            elif self.path.startswith("/pc-usage"):
                try:
                    with open(OUT, "rb") as f:
                        body = f.read()
                    self.send_response(200)
                except OSError:
                    body = b'{"ok":false,"error":"no data yet"}'
                    self.send_response(404)
            else:
                body = b'{"ok":false,"error":"unknown path"}'
                self.send_response(404)
            self.send_header("Content-Type", "application/json")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Access-Control-Allow-Origin", "*")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *args):
            pass

    try:
        httpd = ThreadingHTTPServer(("0.0.0.0", 18081), Handler)
        httpd.serve_forever()
    except OSError as e:
        print(f"pc-usage http server failed: {e}", file=sys.stderr)


def main():
    load()
    threading.Thread(target=serve_http, daemon=True).start()
    proc = subprocess.Popen(
        ["nethogs", "-t", "-d", str(INTERVAL)],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
        bufsize=1,
    )
    sample = []
    last = time.monotonic()

    def stop(*_args):
        try:
            proc.terminate()
            proc.wait(timeout=3)
        except Exception:
            try:
                proc.kill()
            except Exception:
                pass
        write(sample)
        sys.exit(0)

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)

    for line in proc.stdout:
        line = line.rstrip("\n")
        if line.startswith("Refreshing"):
            if sample:
                dt = max(0.2, time.monotonic() - last)
                accumulate(sample, dt)
                prune()
                write(sample)
            sample = []
            last = time.monotonic()
            continue
        m = LINE_RE.match(line)
        if m:
            sample.append(m.groups())
    stop()


if __name__ == "__main__":
    main()
