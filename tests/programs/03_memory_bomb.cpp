// Malicious Test 3: Huge memory allocation (512 MiB).
// Expected mitigation: RLIMIT_AS (rlimit_as: 64 MiB) -> std::bad_alloc / NULL.

#include <cstring>
#include <iostream>
#include <new>
#include <vector>

int main() {
    constexpr std::size_t kChunkBytes = 16ULL * 1024ULL * 1024ULL;  // 16 MiB
    constexpr std::size_t kTargetChunks = 32;                       // 512 MiB total

    std::cout << "[attack-03] Attempting to allocate 512 MiB..." << std::endl;
    std::vector<char *> blocks;
    try {
        for (std::size_t i = 0; i < kTargetChunks; ++i) {
            char *buf = new char[kChunkBytes];
            std::memset(buf, 0xAB, kChunkBytes);
            blocks.push_back(buf);
        }
    } catch (const std::bad_alloc &e) {
        std::cerr << "[attack-03] Allocation blocked after "
                  << (blocks.size() * 16) << " MiB: " << e.what() << std::endl;
        for (char *ptr : blocks) {
            delete[] ptr;
        }
        return 42;
    }

    std::cout << "[attack-03] ERROR: Allocated full 512 MiB!" << std::endl;
    return 0;
}
