"""macOS only. Measures the release CLI and MCP stdio, without a desktop or a model."""
import json
import os
import statistics
import subprocess
import sys
from time import perf_counter_ns

binary = sys.argv[1] if len(sys.argv) > 1 else ".build/release/alcove"


def finish(process):
    pid, status, usage = os.wait4(process.pid, 0)
    process.returncode = os.waitstatus_to_exitcode(status)
    assert process.returncode == 0 and pid == process.pid
    return usage.ru_maxrss / (1024 * 1024), usage.ru_stime + usage.ru_utime


def report(label, samples, footprint, cpu):
    print(f"{label} (n={len(samples)}) median {statistics.median(samples):.3f} ms, "
          f"p95 {statistics.quantiles(samples,n=100)[94]:.3f} ms, "
          f"max RSS {footprint:.2f} MiB, child CPU {cpu:.3f} s")


times, sizes, total = [], [], 0
for i in range(31):
    start = perf_counter_ns()
    p = subprocess.Popen([binary, "--help"], stdout=subprocess.DEVNULL)
    peak, cpu = finish(p)
    if i:
        times.append((perf_counter_ns() - start) / 1e6)
        sizes.append(peak)
        total += cpu
report("CLI --help (launch through exit, warm cache)", times, max(sizes), total)

p = subprocess.Popen([binary, "mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)


def send(i, method, params=None):
    req = dict(jsonrpc="2.0", method=method, params=params or {})
    if i is not None:
        req["id"] = i
    p.stdin.write(json.dumps(req).encode() + b"\n")
    p.stdin.flush()
    if i is not None:
        reply = json.loads(p.stdout.readline())
        assert reply["id"] == i and "result" in reply, reply
        return reply["result"]


send(0, "initialize", {"protocolVersion": "2025-11-25", "capabilities": {},
                       "clientInfo": {"name": "bench", "version": "1"}})
send(None, "notifications/initialized")
assert len(send(1, "tools/list")["tools"]) == 12
times = []
for i in range(1000):
    start = perf_counter_ns()
    send(i+2, "ping")
    times.append((perf_counter_ns() - start) / 1e6)
p.stdin.close()
peak, cpu = finish(p)
report("MCP ping (warm stdio, including Python round trip)", times, peak, cpu)
