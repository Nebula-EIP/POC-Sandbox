// Malicious Test 2: Exponential process fork bomb.
// Expected mitigation: Kafel seccomp-bpf policy blocking fork/vfork/clone/clone3
// with KILL_PROCESS (SIGSYS, exit code 159).

#include <iostream>
#include <unistd.h>

int main() {
    std::cout << "[attack-02] Launching fork bomb..." << std::endl;
    while (true) {
        const pid_t pid = fork();
        if (pid < 0) {
            std::cerr << "[attack-02] fork() blocked by kernel" << std::endl;
            return 1;
        }
    }
    return 0;
}
