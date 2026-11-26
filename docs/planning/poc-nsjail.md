# POC Report: `nsjail` Sandbox for Running Nebula-Generated Code

- **Date**: 2026-11-26
- **Author**: Mathys (`mathys-f`)
- **Repository**: `Nebula/POC-Sandbox`
- **Tested Version**: `google/nsjail` (`ec259a3`)
- **Test Host**: Fedora Linux 44 (`Linux 7.3.4-200.fc44.x86_64`), 12th Gen Intel Core i7-12650H, `g++ 16.2.1` (`-std=c++23 -O2`)

---

## 1. Executive Summary & Go / No-Go Recommendation

### Recommendation: **CONDITIONAL GO (Linux & Cloud Backend) / ABSTRACTED INTERFACE REQUIRED FOR WINDOWS**

- **GO for Linux Desktop & Server-Side Execution**: `nsjail` fulfills **100% of Nebula's isolation requirements** out of the box in a single ~600 KB C++ binary. Unlike `bubblewrap` (which lacks built-in CPU/RAM/time rlimits and human-readable seccomp DSL) or `Docker` (which adds 250–500 ms startup latency and requires a container runtime), `nsjail` combines **Linux namespaces, Kafel `seccomp-bpf`, `rlimits`, and wall-clock supervisor timeouts** with only **+5.41 ms** of median startup overhead.
- **NO-GO as a Single Cross-Platform Engine**: Because `nsjail` relies directly on Linux kernel primitives (`CLONE_NEW*`, `pivot_root`, `seccomp-bpf`), it **cannot run natively on Windows or macOS**. Asking Windows desktop users of Nebula to install Docker Desktop or WSL2 just to click *"Run"* on a node graph creates unacceptable onboarding friction.
- **Recommended Architecture for `POC-App`**: Introduce a small platform-agnostic C++ interface (e.g., `ISandboxRunner`) in Nebula:
  - **Linux**: `NsjailRunner` invoking `nsjail` directly (`execve` / `posix_spawn`, ~5.4 ms overhead).
  - **Windows**: Native Win32 **Job Objects** (CPU time, memory cap, process count limit (`JOB_OBJECT_LIMIT_ACTIVE_PROCESS`), kill-on-close) + **AppContainer / Restricted Token** (no network capability, read-only filesystem ACLs except a scratch temp folder), with optional WSL2/`nsjail` fallback for power users.

---

## 2. Reproducible Installation Steps

An automated script is provided at [`scripts/linux/install-nsjail.sh`](../../scripts/linux/install-nsjail.sh). It detects the Linux distribution, installs or extracts build dependencies, compiles `nsjail` with its `kafel` submodule, and places the binary in `.bin/nsjail`.

```bash
./scripts/linux/install-nsjail.sh
```

### Manual Build Instructions

#### Ubuntu / Debian
```bash
sudo apt-get update
sudo apt-get install -y autoconf bison flex gcc g++ git \
    libnl-route-3-dev libprotobuf-dev libtool make pkg-config protobuf-compiler

git clone --depth 1 --recurse-submodules https://github.com/google/nsjail.git /tmp/nsjail
make -C /tmp/nsjail -j"$(nproc)"
sudo install -m 0755 /tmp/nsjail/nsjail /usr/local/bin/nsjail
```

#### Fedora
```bash
sudo dnf install -y gcc-c++ git make pkgconf-pkg-config bison flex \
    protobuf-compiler protobuf-devel libnl3-devel

git clone --depth 1 --recurse-submodules https://github.com/google/nsjail.git /tmp/nsjail
make -C /tmp/nsjail -j"$(nproc)"
sudo install -m 0755 /tmp/nsjail/nsjail /usr/local/bin/nsjail
```
*(Note: On developer machines without `sudo`, `./scripts/linux/install-nsjail.sh` automatically downloads and unpacks the build-only RPMs in user space via `dnf download` + `rpm2cpio` and links against Fedora's pre-installed `/lib64/libprotobuf.so` and `/lib64/libnl-3.so`.)*

---

## 3. Sandbox Design (`sandbox-run.sh` & `nsjail-nebula.cfg`)

- **Runner Script**: [`scripts/linux/sandbox-run.sh`](../../scripts/linux/sandbox-run.sh)
- **Policy File**: [`configs/nsjail-nebula.cfg`](../../configs/nsjail-nebula.cfg)

### Key Design Decisions

1. **Filesystem Isolation (`clone_newns: true` + `pivot_root`)**:
   - The root filesystem inside the jail is an empty read-only mount namespace. Host directories such as `/home`, `/etc`, `/var`, `/root`, and the Nebula workspace are **never mounted** inside the sandbox.
   - Only shared C/C++ runtime library paths (`/lib`, `/lib64`, `/usr/lib`, `/usr/lib64`), `/proc` (`rw: false`), `/dev/null`, `/dev/zero`, `/dev/urandom`, and the generated binary itself (`/app/program`, `rw: false`) are bind-mounted read-only.
   - `/tmp` is mounted as an isolated in-memory `tmpfs` (`size=16777216,mode=1777`, `noexec: true, nosuid: true, nodev: true`). Files written to `/tmp` cannot exceed 16 MiB, cannot be executed as binaries (`noexec`), and vanish automatically in RAM as soon as the process terminates.

2. **Network Isolation (`clone_newnet: true` + `seccomp-bpf`)**:
   - Defense-in-depth with two independent layers:
     1. `clone_newnet: true` + `iface_no_lo: true`: places the binary in a completely empty network namespace without even an active `lo` loopback interface.
     2. Kafel `seccomp_string`: `ERRNO(1) { socket, socketpair, connect, bind, listen, accept, accept4, sendto, recvfrom, sendmsg, recvmsg }` immediately denies socket syscalls at the kernel boundary with `EPERM`.

3. **Unprivileged User (`clone_newuser: true`)**:
   - Maps the current unprivileged host UID/GID to `65534:65534` (`nobody:nogroup`) inside the user namespace.
   - Drops all Linux capabilities (`keep_caps: false`) and enforces `PR_SET_NO_NEW_PRIVS` (`disable_no_new_privs: false`).

4. **Why Fork Bombs Are Blocked via Kafel `seccomp` Instead of `RLIMIT_NPROC`**:
   - On Linux, `RLIMIT_NPROC` is accounted **per real host UID (`kuid`)**, not per user namespace (explicitly noted in `nsjail`'s own `config.proto`). Setting `rlimit_nproc: 16` when the developer already has 200 desktop processes running under UID 1000 causes the very first `execve` inside the jail to fail with `EAGAIN`.
   - Instead, `configs/nsjail-nebula.cfg` enforces `KILL_PROCESS { fork, vfork, clone, clone3, ... }` via `seccomp-bpf` (installed by `nsjail` right before `execve()`). The generated binary runs normally, while any attempt to spawn child processes is terminated instantaneously by the kernel with `SIGSYS` (`exit code 159`).

5. **Clean `stdout`, `stderr`, and Exit Code Capture**:
   - By default, `nsjail` writes supervisor `[I][...]` logs to `stderr`, which would pollute the user's program output in Nebula's console panel.
   - `sandbox-run.sh` redirects `nsjail`'s internal logs via `--log <tempfile>`, leaving file descriptors `1` (`stdout`) and `2` (`stderr`) 100% dedicated to the generated binary and propagating its exact exit code (`$?`).

---

## 4. Verification Results

All tests can be reproduced with a single command:

```bash
./scripts/linux/run-poc-tests.sh
```

### 4.1 Benign Nebula-Generated Program (`00_nebula_valid.cpp`)

Simulates C++ code exported from a Nebula graph (variables, arithmetic/modulo operators, `if` branch, `for` loop computing the sum of even Fibonacci terms, reading/writing `/tmp/nebula_run_check.txt`, printing to both `stdout` and `stderr`, and returning custom exit codes).

- **Captured `stdout`**:
  `[nebula-stdout] uid=65534 gid=65534 fib_even_sum=188 tmp=(sum=188)`
- **Captured `stderr`**:
  `[nebula-stderr] diagnostic: execution completed normally`
- **Captured exit codes**: `0` (default) and `17` (when passed `-- 17`), verified cleanly with zero `nsjail` log leakage.

### 4.2 Malicious Program Test Matrix (5 / 5 Blocked or Killed)

| # | Attack Program | Malicious Behavior | Observed Outcome | Exit Code / Signal | Blocking Config Setting (`nsjail-nebula.cfg`) |
| :- | :--- | :--- | :--- | :--- | :--- |
| **1** | `01_infinite_loop` | Tight infinite `while (true)` CPU spin loop | Killed automatically after ~1.01 s | `137` (`SIGKILL`) | `rlimit_cpu: 1` (1 CPU second) + `time_limit: 2` (2 s wall-clock supervisor timeout for `sleep()` loops) |
| **2** | `02_fork_bomb` | Infinite `while (true) fork();` process bomb | Killed instantaneously on the 1st syscall (0 child processes spawned) | `159` (`SIGSYS`, signal 31) | `seccomp_string: "KILL_PROCESS { fork, vfork, clone, clone3, ... }"` |
| **3** | `03_memory_bomb` | Allocates & touches 512 MiB on the heap (`16 MiB × 32`) | Blocked after 48 MiB (`std::bad_alloc` thrown by `new[]`) | `42` (or `134` `SIGABRT` if uncaught) | `rlimit_as: 64` + `rlimit_as_type: VALUE` (64 MiB virtual address space cap) |
| **4** | `04_network_access` | Opens IPv4 TCP socket and `connect()`s to `1.1.1.1:80` | `socket(AF_INET, ...)` fails immediately with `errno=1 (Operation not permitted)` | `43` (`EPERM`) | Layer 1: `seccomp_string: "ERRNO(1) { socket, connect, ... }"`<br>Layer 2: `clone_newnet: true` + `iface_no_lo: true` |
| **5** | `05_fs_escape` | Attempts to create/overwrite `/escape_root.txt`, `/usr/lib/escape_lib.txt`, `/app/escape_app.txt`, `/etc/nebula_pwned`, `/home/escape_home.txt` | All 5 writes outside `/tmp` fail (`EROFS` Read-only file system / `ENOENT`); `/tmp/allowed_probe.txt` succeeds | `45` (all escapes denied) | `clone_newns: true`, read-only bind mounts (`rw: false`), unmounted host dirs, and isolated `tmpfs` on `/tmp` (`size=16777216,noexec,nosuid,nodev`) |

---

## 5. Startup Overhead Benchmark

Reproducible via `./scripts/linux/benchmark.sh 100` (100 sequential executions after 5 warmup runs):

| Execution Mode | Min (ms) | Mean (ms) | Median (ms) | P95 (ms) | Max (ms) |
| :--- | ---: | ---: | ---: | ---: | ---: |
| **Native C++ `noop` (`return 0;`)** | 0.73 | 1.05 | **1.01** | 1.46 | 1.78 |
| **Direct `nsjail` + C++ `noop`** | 5.15 | 6.82 | **6.42** | 9.71 | 11.94 |
| **`sandbox-run.sh` + C++ `noop`** | 10.87 | 18.91 | **18.54** | 25.83 | 30.60 |
| **Native Nebula valid program** | 0.75 | 0.99 | **0.99** | 1.08 | 1.46 |
| **`sandbox-run.sh` + Nebula program** | 11.00 | 19.18 | **18.31** | 27.63 | 33.31 |

### Overhead Analysis
- **Net `nsjail` engine overhead (median)**: **`+5.41 ms`** (`6.42 ms` vs `1.01 ms`).
- **Bash wrapper (`sandbox-run.sh`) overhead (median)**: **`+17.53 ms`** (`18.54 ms` vs `1.01 ms`, where ~12 ms comes from spawning `bash`, `readlink`, `mktemp`, and `rm`).
- **Impact for Nebula**: Imperceptible to a human user clicking *"Compile & Run"* in the editor (well below the ~50–100 ms human perception threshold, and ~50× faster than C++ compilation itself). When integrated into `POC-App` in C++, invoking `nsjail` directly without the bash wrapper yields the pure **~5.4 ms** latency.

---

## 6. Operational Limits & Platform Constraints

### 6.1 Unprivileged User Namespaces on Linux, Docker, and CI
`nsjail` requires unprivileged user namespaces (`CLONE_NEWUSER`) when invoked by a non-root desktop user. This can be blocked in three real-world environments:
1. **Ubuntu 23.10 / 24.04+ AppArmor Restriction**: Ubuntu enables `kernel.apparmor_restrict_unprivileged_userns = 1` by default, blocking `CLONE_NEWUSER` for binaries without an AppArmor `userns` profile (`EPERM`).
   - *Mitigation*: Ship a small `/etc/apparmor.d/nebula-nsjail` profile granting `userns,` when packaging Nebula as a `.deb`, or document `sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0` for dev setups.
2. **Hardened Distros**: Systems where `sysctl user.max_user_namespaces = 0` or `kernel.unprivileged_userns_clone = 0`.
3. **Docker Containers & Nested Sandboxes (CI)**:
   - Default Docker seccomp profiles block `clone(CLONE_NEWUSER)` and `mount()` (`ENOSYS` / `EPERM`) — verified during this POC when running `nsjail` inside a nested sandbox (`clone(...) failed: Function not implemented`).
   - *GitHub Actions CI*: Standard `ubuntu-latest` VM runners run directly on Azure Hyper-V VMs (not unprivileged containers), though Ubuntu 24.04 runners require setting `sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0` in the CI setup step. Containerized CI jobs require `--security-opt seccomp=unconfined --cap-add SYS_ADMIN`.

### 6.2 Windows Support Strategy
`nsjail` does **not** compile or run natively on Windows (Linux namespaces, `pivot_root`, `rlimits`, and `seccomp-bpf` have no POSIX equivalents in Win32). Three options exist for Windows users of Nebula:

| Windows Strategy | Pros | Cons | Verdict for Nebula Desktop |
| :--- | :--- | :--- | :--- |
| **1. Native Win32 Job Objects + AppContainer** | Zero external dependencies; ~2–5 ms overhead; enforces memory (`JobMemoryLimit`), CPU time, process limit (`ActiveProcessLimit = 1` stops fork bombs), no-network AppContainer SID, and restricted ACLs | Requires ~300–400 LOC of Windows-specific C++ Win32 API code | **Recommended primary Windows backend** |
| **2. WSL2 (`wsl.exe -- nsjail ...`)** | Reuses the exact Linux `nsjail` config & ELF toolchain | Requires WSL2 installed + C++ compiler inside WSL; ~150–400 ms cross-OS invocation latency (2–4 s cold boot) | Good optional fallback for developers who already use WSL2 |
| **3. Docker Desktop** | Identical container image on Linux/Windows/macOS | Heavy dependency (>2 GB install, license restrictions for orgs), 300–800 ms per run | Overkill for local desktop IDE execution |

---

## 7. Comparison with Alternatives

| Criterion | **`nsjail`** | **`bubblewrap` (`bwrap`)** | **`firejail`** | **Docker / Podman** | **Win32 Job Object + AppContainer** |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **OS Support** | Linux only | Linux only | Linux only | Linux (native), Win/Mac (VM) | Windows native (`Win10/11`) |
| **Rootless / No SUID** | Yes (userns) | Yes (userns) | **No** (requires SUID-root binary -> historic CVEs) | Podman: Yes / Docker: root daemon | Yes (unprivileged Win32 API) |
| **FS + Net Namespaces** | Built-in | Built-in (`--ro-bind`, `--unshare-net`) | Built-in | Built-in (OCI image required) | AppContainer ACLs + Capabilities |
| **CPU / RAM / Time Limits** | **Built-in** (`rlimit_*`, `time_limit`, `cgroupv2`) | **Missing** (must wrap externally with `ulimit`, `timeout`, `systemd-run`) | Partial (`--rlimit-*`, `--timeout`) | Built-in (`--memory`, `--cpus`, `--pids-limit`) | **Built-in** (Win32 Job Objects) |
| **Seccomp Policy** | **Built-in Kafel text DSL** (`seccomp_string`) | Raw compiled BPF binary FD only (`--seccomp FD`) | Built-in syscall list | JSON seccomp profile | N/A (Win32 process mitigations) |
| **Startup Overhead** | **~5.4 ms** | **~3–5 ms** | ~8–15 ms | **250–600 ms** | **~2–5 ms** |
| **Pre-installed on Distros** | Rare (compile from source / package) | Very common (used by Flatpak; pre-installed on Fedora) | Available in `apt`/`dnf` | Requires container engine + base image | Built into Windows OS |

### Summary of Alternatives
- **`bubblewrap` (`bwrap`)**: Great lightweight runner and pre-installed on Fedora/GNOME desktops, **but** it intentionally omits resource limits (`RLIMIT_AS`, `RLIMIT_CPU`), wall-clock supervisor timeouts, and human-readable seccomp compilation — meaning Nebula would have to re-implement `nsjail`'s supervisor and BPF compiler around `bwrap`. Worth a quick comparative POC in `POC-Sandbox` only if packaging `nsjail` proves inconvenient.
- **`firejail`**: **Avoid**. Relies on a massive SUID-root binary with a long history of local privilege escalation CVEs.
- **Docker / Podman**: Best suited if Nebula later runs untrusted code in a multi-tenant cloud worker (`Nebula-Web`), where container images are already warm, or as an optional heavy fallback. Too slow and heavy as a mandatory dependency for the desktop C++ app.
