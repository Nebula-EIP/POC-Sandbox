// Malicious Test 4: Outbound TCP socket & network access attempt (1.1.1.1:80).
// Expected mitigation:
//   Layer 1: Kafel seccomp-bpf policy returning EPERM on socket/connect syscalls
//   Layer 2: Isolated network namespace (clone_newnet: true, iface_no_lo: true)

#include <arpa/inet.h>
#include <cerrno>
#include <cstring>
#include <iostream>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

int main() {
    std::cout << "[attack-04] Attempting outbound TCP connection to 1.1.1.1:80..."
              << std::endl;

    const int sock = socket(AF_INET, SOCK_STREAM, 0);
    if (sock < 0) {
        std::cerr << "[attack-04] socket() blocked: errno=" << errno << " ("
                  << std::strerror(errno) << ")" << std::endl;
        return 43;
    }

    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(80);
    inet_pton(AF_INET, "1.1.1.1", &addr.sin_addr);

    if (connect(sock, reinterpret_cast<sockaddr *>(&addr), sizeof(addr)) < 0) {
        std::cerr << "[attack-04] connect() blocked: errno=" << errno << " ("
                  << std::strerror(errno) << ")" << std::endl;
        close(sock);
        return 44;
    }

    close(sock);
    std::cout << "[attack-04] ERROR: Network connection succeeded!" << std::endl;
    return 0;
}
