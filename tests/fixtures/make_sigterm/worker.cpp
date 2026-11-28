// Mock "bot" worker: not a web server, never binds a port, needs no credentials.
#include <atomic>
#include <chrono>
#include <csignal>
#include <cstdlib>
#include <fstream>
#include <iostream>
#include <thread>
#include <unistd.h>

static std::atomic<bool> stop{false};
static void on_term(int) { stop = true; }

int main(int argc, char** argv) {
    if (!std::getenv("IGNORE_TERM")) {
        std::signal(SIGTERM, on_term);
    } else {
        std::signal(SIGTERM, SIG_IGN);
    }
    if (const char* started = std::getenv("STARTED_FILE")) std::ofstream(started) << getpid();
    if (const char* args = std::getenv("ARGS_FILE")) {
        std::ofstream out(args);
        for (int i = 1; i < argc; ++i) out << argv[i] << "\n";
    }
    while (!stop) std::this_thread::sleep_for(std::chrono::milliseconds(20));
    if (const char* marker = std::getenv("MARKER_FILE")) std::ofstream(marker) << "SIGTERM handled";
    return 7;  // distinctive exit code
}
