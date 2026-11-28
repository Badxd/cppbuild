// A minimal C++20 *worker* (not a web server): it loops until Heroku sends SIGTERM, then exits cleanly.
#include <atomic>
#include <chrono>
#include <csignal>
#include <concepts>
#include <iostream>
#include <thread>

namespace {
std::atomic<bool> stop_requested{false};
void on_signal(int) { stop_requested = true; }

template <std::integral T>
constexpr T tick_interval_ms(T base) { return base * 2; }
}  // namespace

int main() {
    std::signal(SIGTERM, on_signal);
    std::signal(SIGINT, on_signal);
    std::cout << "example_worker started (C++ standard " << __cplusplus << ")" << std::endl;
    std::uint64_t ticks = 0;
    while (!stop_requested) {
        std::this_thread::sleep_for(std::chrono::milliseconds(tick_interval_ms(500)));
        if (++ticks % 30 == 0) std::cout << "alive, ticks=" << ticks << std::endl;
    }
    std::cout << "SIGTERM received, shutting down cleanly" << std::endl;
    return 0;
}
