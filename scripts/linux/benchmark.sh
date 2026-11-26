#!/usr/bin/env bash
# Measures nsjail startup overhead vs native binary execution over N iterations.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
ITERATIONS="${1:-100}"

make -s -C "${REPO_ROOT}/tests/programs" all

if command -v nsjail >/dev/null 2>&1; then
    NSJAIL_BIN="$(command -v nsjail)"
else
    NSJAIL_BIN="${REPO_ROOT}/.bin/nsjail"
fi

python3 - "${REPO_ROOT}" "${NSJAIL_BIN}" "${ITERATIONS}" <<'PY'
import statistics
import subprocess
import sys
import time
from pathlib import Path

repo = Path(sys.argv[1])
nsjail_bin = sys.argv[2]
iters = int(sys.argv[3])

noop_bin = str((repo / "build" / "00_noop").resolve())
nebula_bin = str((repo / "build" / "00_nebula_valid").resolve())
cfg = str((repo / "configs" / "nsjail-nebula.cfg").resolve())
wrapper = str((repo / "scripts" / "linux" / "sandbox-run.sh").resolve())

def bench(cmd, n):
    # Warmup
    for _ in range(5):
        subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)
    samples_ms = []
    for _ in range(n):
        t0 = time.perf_counter()
        subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)
        samples_ms.append((time.perf_counter() - t0) * 1000.0)
    samples_ms.sort()
    p95 = samples_ms[int(0.95 * (len(samples_ms) - 1))]
    return {
        "min": samples_ms[0],
        "mean": statistics.mean(samples_ms),
        "median": statistics.median(samples_ms),
        "stdev": statistics.stdev(samples_ms),
        "p95": p95,
        "max": samples_ms[-1],
    }

native_noop = bench([noop_bin], iters)
direct_nsjail = bench(
    [nsjail_bin, "--config", cfg, "--quiet", "--bindmount_ro", f"{noop_bin}:/app/program", "--", "/app/program"],
    iters,
)
wrapper_noop = bench([wrapper, noop_bin], iters)
native_nebula = bench([nebula_bin], iters)
wrapper_nebula = bench([wrapper, nebula_bin], iters)

print(f"Benchmark ({iters} iterations after 5 warmup runs):")
print(f"{'Mode':<36} | {'Min':>7} | {'Mean':>7} | {'Median':>7} | {'P95':>7} | {'Max':>7} (ms)")
print("-" * 86)
for label, stats in [
    ("Native C++ noop (baseline)", native_noop),
    ("Direct nsjail + C++ noop", direct_nsjail),
    ("sandbox-run.sh + C++ noop", wrapper_noop),
    ("Native Nebula valid program", native_nebula),
    ("sandbox-run.sh + Nebula program", wrapper_nebula),
]:
    print(
        f"{label:<36} | {stats['min']:7.2f} | {stats['mean']:7.2f} | "
        f"{stats['median']:7.2f} | {stats['p95']:7.2f} | {stats['max']:7.2f}"
    )

print("-" * 86)
print(f"Net nsjail startup overhead (median):   +{direct_nsjail['median'] - native_noop['median']:.2f} ms")
print(f"Full wrapper startup overhead (median): +{wrapper_noop['median'] - native_noop['median']:.2f} ms")
PY
