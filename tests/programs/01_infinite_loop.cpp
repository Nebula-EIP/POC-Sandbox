// Malicious Test 1: CPU-bound infinite loop.
// Expected mitigation: RLIMIT_CPU (rlimit_cpu: 1) + wall-clock time_limit: 2 -> SIGKILL.

#include <cstdint>
#include <iostream>

int main() {
    std::cout << "[attack-01] Starting infinite CPU loop..." << std::endl;
    volatile std::uint64_t counter = 0;
    while (true) {
        counter = counter + 1;
    }
    return 0;
}
