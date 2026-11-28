// Mock music-bot worker. It only proves that the libntgcalls *dependency* links and loads;
// it does NOT start a call, stream audio or talk to Telegram.
#include <cstdlib>
#include <iostream>
#include <ntgcalls.h>

int main() {
    const char* token = std::getenv("BOT_TOKEN");  // never printed
    std::cout << "musicbot_mock worker ready; token " << (token ? "present" : "absent")
              << "; ntgcalls " << ntgcalls_fake_version() << "\n";
    return 0;
}
