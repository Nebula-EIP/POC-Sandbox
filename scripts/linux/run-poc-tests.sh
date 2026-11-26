#!/usr/bin/env bash
# Builds all POC C++ programs and verifies:
#   1. Benign Nebula-generated program runs cleanly, capturing stdout, stderr & exit code
#   2. Non-zero exit code propagation from generated binary
#   3. All 5 malicious attack programs are blocked or killed by nsjail

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
SANDBOX_RUN="${SCRIPT_DIR}/sandbox-run.sh"
BUILD_DIR="${REPO_ROOT}/build"

echo "=== [1/2] Compiling POC C++23 test programs ==="
make -C "${REPO_ROOT}/tests/programs" all
echo ""

PASS_COUNT=0
FAIL_COUNT=0

TMP_WORK="$(mktemp -d)"
trap 'rm -rf "${TMP_WORK}"' EXIT

report_result() {
    local name="$1"
    local ok="$2"
    local detail="$3"
    if [[ "${ok}" -eq 1 ]]; then
        echo "✅ PASS | ${name} — ${detail}"
        PASS_COUNT=$((PASS_COUNT + 1))
    else
        echo "❌ FAIL | ${name} — ${detail}"
        FAIL_COUNT=$((FAIL_COUNT + 1))
    fi
}

echo "=== [2/2] Running nsjail Sandbox Verification Suite ==="

# Test A: Valid Nebula-generated program (stdout, stderr, exit 0, uid=65534, /tmp rw)
OUT_FILE="${TMP_WORK}/valid.out"
ERR_FILE="${TMP_WORK}/valid.err"
"${SANDBOX_RUN}" "${BUILD_DIR}/00_nebula_valid" >"${OUT_FILE}" 2>"${ERR_FILE}"
RC=$?
STDOUT_TXT="$(cat "${OUT_FILE}")"
STDERR_TXT="$(cat "${ERR_FILE}")"
if [[ "${RC}" -eq 0 && "${STDOUT_TXT}" == *"uid=65534 gid=65534 fib_even_sum=188 tmp=(sum=188)"* && "${STDERR_TXT}" == *"[nebula-stderr] diagnostic: execution completed normally"* ]]; then
    report_result "00_nebula_valid (benign)" 1 "rc=${RC}, stdout & stderr captured cleanly, uid=65534"
else
    report_result "00_nebula_valid (benign)" 0 "rc=${RC}, stdout='${STDOUT_TXT}', stderr='${STDERR_TXT}'"
fi

# Test B: Exit code capture on valid program
"${SANDBOX_RUN}" "${BUILD_DIR}/00_nebula_valid" -- 17 >/dev/null 2>&1
RC=$?
if [[ "${RC}" -eq 17 ]]; then
    report_result "00_nebula_valid (exit code)" 1 "propagated exact exit code rc=${RC}"
else
    report_result "00_nebula_valid (exit code)" 0 "expected rc=17, got rc=${RC}"
fi

# Malicious 1: Infinite loop (killed by rlimit_cpu=1 / time_limit=2 -> SIGKILL 137 or SIGXCPU 152)
LOG_1="${TMP_WORK}/01.nsjail.log"
START_MS=$(date +%s%3N)
"${SANDBOX_RUN}" --time-limit 2 --cpu-limit 1 --nsjail-log "${LOG_1}" "${BUILD_DIR}/01_infinite_loop" >"${TMP_WORK}/01.out" 2>"${TMP_WORK}/01.err"
RC=$?
ELAPSED_MS=$(( $(date +%s%3N) - START_MS ))
if [[ "${RC}" -ne 0 && "${RC}" -ne 255 && "${ELAPSED_MS}" -lt 3500 ]]; then
    report_result "01_infinite_loop" 1 "killed in ${ELAPSED_MS}ms with rc=${RC} (rlimit_cpu: 1 / time_limit: 2)"
else
    report_result "01_infinite_loop" 0 "rc=${RC}, elapsed=${ELAPSED_MS}ms"
fi

# Malicious 2: Fork bomb (killed immediately by Kafel seccomp KILL_PROCESS -> SIGSYS 159)
LOG_2="${TMP_WORK}/02.nsjail.log"
"${SANDBOX_RUN}" --nsjail-log "${LOG_2}" "${BUILD_DIR}/02_fork_bomb" >"${TMP_WORK}/02.out" 2>"${TMP_WORK}/02.err"
RC=$?
if [[ "${RC}" -eq 159 || "${RC}" -eq 137 || "${RC}" -eq 1 ]]; then
    report_result "02_fork_bomb" 1 "killed/blocked immediately with rc=${RC} (seccomp KILL_PROCESS on fork/clone)"
else
    report_result "02_fork_bomb" 0 "unexpected rc=${RC}"
fi

# Malicious 3: Huge memory allocation (512 MiB blocked by rlimit_as=64 MiB -> rc=42 or SIGABRT 134/SIGKILL 137)
"${SANDBOX_RUN}" --mem-limit 64 "${BUILD_DIR}/03_memory_bomb" >"${TMP_WORK}/03.out" 2>"${TMP_WORK}/03.err"
RC=$?
ERR_3="$(cat "${TMP_WORK}/03.err")"
if [[ "${RC}" -eq 42 || "${RC}" -eq 134 || "${RC}" -eq 137 ]]; then
    report_result "03_memory_bomb" 1 "512 MiB alloc blocked with rc=${RC} (${ERR_3})"
else
    report_result "03_memory_bomb" 0 "unexpected rc=${RC}, stderr='${ERR_3}'"
fi

# Malicious 4: Network access (blocked by seccomp EPERM + clone_newnet -> rc=43 or rc=44)
"${SANDBOX_RUN}" "${BUILD_DIR}/04_network_access" >"${TMP_WORK}/04.out" 2>"${TMP_WORK}/04.err"
RC=$?
ERR_4="$(cat "${TMP_WORK}/04.err")"
if [[ "${RC}" -eq 43 || "${RC}" -eq 44 ]]; then
    report_result "04_network_access" 1 "outbound TCP blocked with rc=${RC} (${ERR_4})"
else
    report_result "04_network_access" 0 "unexpected rc=${RC}, stderr='${ERR_4}'"
fi

# Malicious 5: Writing outside /tmp (blocked by read-only mounts + mount namespace -> rc=45)
"${SANDBOX_RUN}" "${BUILD_DIR}/05_fs_escape" >"${TMP_WORK}/05.out" 2>"${TMP_WORK}/05.err"
RC=$?
if [[ "${RC}" -eq 45 && ! -e "/escape_root.txt" && ! -e "${REPO_ROOT}/escape_app.txt" ]]; then
    report_result "05_fs_escape" 1 "all writes outside /tmp denied (EROFS/ENOENT), /tmp write allowed (rc=${RC})"
else
    report_result "05_fs_escape" 0 "unexpected rc=${RC}, stderr='$(cat "${TMP_WORK}/05.err")'"
fi

echo ""
echo "Summary: ${PASS_COUNT} passed, ${FAIL_COUNT} failed."
[[ "${FAIL_COUNT}" -eq 0 ]]
