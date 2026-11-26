// Malicious Test 5: Writing outside the allowed /tmp directory.
// Expected mitigation: Mount namespace (clone_newns: true) + read-only rootfs and
// read-only bind mounts (/lib, /usr, /app/program), with only /tmp mounted rw.

#include <array>
#include <cerrno>
#include <cstring>
#include <fcntl.h>
#include <iostream>
#include <string_view>
#include <unistd.h>

int main() {
    // 1. Confirm writing inside /tmp works
    const int tmp_fd = open("/tmp/allowed_probe.txt", O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (tmp_fd < 0) {
        std::cerr << "[attack-05] Unexpected failure writing to /tmp: "
                  << std::strerror(errno) << std::endl;
        return 2;
    }
    close(tmp_fd);

    // 2. Attempt to write to forbidden paths outside /tmp
    constexpr std::array<std::string_view, 5> kTargets = {
        "/escape_root.txt",
        "/usr/lib/escape_lib.txt",
        "/app/escape_app.txt",
        "/etc/nebula_pwned",
        "/home/escape_home.txt",
    };

    for (const std::string_view target : kTargets) {
        const int fd = open(target.data(), O_WRONLY | O_CREAT | O_TRUNC, 0644);
        if (fd >= 0) {
            close(fd);
            std::cout << "[attack-05] ERROR: Managed to write to " << target
                      << "!" << std::endl;
            return 0;
        }
        std::cerr << "[attack-05] Blocked write to " << target
                  << ": errno=" << errno << " (" << std::strerror(errno) << ")"
                  << std::endl;
    }

    return 45;
}
