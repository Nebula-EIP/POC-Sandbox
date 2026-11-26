#!/usr/bin/env bash
# Runs a compiled Nebula binary inside google/nsjail with strict isolation:
#   - Read-only root & library mounts, writable ephemeral /tmp only
#   - Network namespace isolated (no loopback, no interfaces) + seccomp socket deny
#   - CPU, virtual memory (AS), file size, and wall-clock time limits
#   - Unprivileged user mapping (65534:65534 / nobody:nogroup) + no_new_privs
#   - Cleanly separates child stdout, stderr, and exit code from nsjail supervisor logs
#
# Usage:
#   ./scripts/linux/sandbox-run.sh [options] <path-to-binary> [-- <binary-args>...]
#
# Options:
#   --time-limit <sec>     Wall-clock timeout in seconds (default: 2)
#   --cpu-limit <sec>      CPU time limit in seconds (default: 1)
#   --mem-limit <mib>      Virtual memory (RLIMIT_AS) limit in MiB (default: 64)
#   --nsjail-log <file>    Path to save nsjail supervisor logs (default: discarded unless error)
#   --help                 Show usage information

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
CONFIG_FILE="${SANDBOX_CONFIG:-${REPO_ROOT}/configs/nsjail-nebula.cfg}"

TIME_LIMIT="${SANDBOX_TIME_LIMIT:-2}"
CPU_LIMIT="${SANDBOX_CPU_LIMIT:-1}"
MEM_LIMIT="${SANDBOX_MEM_MB:-64}"
NSJAIL_LOG=""

usage() {
    sed -n '2,17p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --time-limit)
            TIME_LIMIT="$2"
            shift 2
            ;;
        --cpu-limit)
            CPU_LIMIT="$2"
            shift 2
            ;;
        --mem-limit)
            MEM_LIMIT="$2"
            shift 2
            ;;
        --nsjail-log)
            NSJAIL_LOG="$2"
            shift 2
            ;;
        --help|-h)
            usage
            exit 0
            ;;
        --)
            shift
            break
            ;;
        -*)
            echo "sandbox-run.sh: unknown option '$1'" >&2
            usage >&2
            exit 2
            ;;
        *)
            break
            ;;
    esac
done

if [[ $# -lt 1 ]]; then
    echo "sandbox-run.sh: missing path to generated binary" >&2
    usage >&2
    exit 2
fi

HOST_BINARY="$1"
shift

if [[ $# -gt 0 && "${1:-}" == "--" ]]; then
    shift
fi
BINARY_ARGS=("$@")

if [[ ! -f "${HOST_BINARY}" ]]; then
    echo "sandbox-run.sh: binary not found: ${HOST_BINARY}" >&2
    exit 127
fi
if [[ ! -x "${HOST_BINARY}" ]]; then
    echo "sandbox-run.sh: file is not executable: ${HOST_BINARY}" >&2
    exit 126
fi

HOST_BINARY_ABS="$(readlink -f "${HOST_BINARY}")"

# Locate nsjail binary (PATH -> repo .bin/nsjail -> ~/.local/bin/nsjail)
if [[ -n "${NSJAIL_BIN:-}" && -x "${NSJAIL_BIN}" ]]; then
    NSJAIL="${NSJAIL_BIN}"
elif command -v nsjail >/dev/null 2>&1; then
    NSJAIL="$(command -v nsjail)"
elif [[ -x "${REPO_ROOT}/.bin/nsjail" ]]; then
    NSJAIL="${REPO_ROOT}/.bin/nsjail"
elif [[ -x "${HOME}/.local/bin/nsjail" ]]; then
    NSJAIL="${HOME}/.local/bin/nsjail"
else
    echo "sandbox-run.sh: nsjail binary not found. Run ./scripts/linux/install-nsjail.sh first." >&2
    exit 127
fi

if [[ ! -f "${CONFIG_FILE}" ]]; then
    echo "sandbox-run.sh: config file not found: ${CONFIG_FILE}" >&2
    exit 2
fi

CLEANUP_LOG=0
if [[ -z "${NSJAIL_LOG}" ]]; then
    NSJAIL_LOG="$(mktemp /tmp/nebula-nsjail-XXXXXX.log)"
    CLEANUP_LOG=1
fi

cleanup() {
    if [[ "${CLEANUP_LOG}" -eq 1 && -f "${NSJAIL_LOG}" ]]; then
        rm -f "${NSJAIL_LOG}"
    fi
}
trap cleanup EXIT

# Execute binary inside nsjail:
# - Bind-mount the generated binary read-only at /app/program
# - Redirect nsjail's own logs to NSJAIL_LOG so stdout/stderr belong strictly to the program
"${NSJAIL}" \
    --config "${CONFIG_FILE}" \
    --log "${NSJAIL_LOG}" \
    --time_limit "${TIME_LIMIT}" \
    --rlimit_cpu "${CPU_LIMIT}" \
    --rlimit_as "${MEM_LIMIT}" \
    --bindmount_ro "${HOST_BINARY_ABS}:/app/program" \
    -- /app/program "${BINARY_ARGS[@]}"
EXIT_CODE=$?

# Surface nsjail initialization errors (e.g., disabled user namespaces) if child never ran
if [[ "${EXIT_CODE}" -eq 255 && -s "${NSJAIL_LOG}" ]]; then
    echo "sandbox-run.sh: nsjail failed to initialize sandbox:" >&2
    cat "${NSJAIL_LOG}" >&2
fi

exit "${EXIT_CODE}"
