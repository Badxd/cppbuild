// Mock of a CppGram-style MTProto client skeleton. It uses the same libraries but never touches
// the network and needs no Telegram credentials.
#include <concepts>
#include <iostream>
#include <string>

#include <boost/version.hpp>
#include <curl/curl.h>
#include <nlohmann/json.hpp>
#include <openssl/ssl.h>
#include <sqlite3.h>
#include <zlib.h>

template <std::integral T>
constexpr T twice(T v) { return v * 2; }

int main() {
    static_assert(twice(21) == 42);
    unsigned char digest[32] = {};
    const unsigned char data[] = "cppgram";
    SHA256(data, sizeof(data) - 1, digest);

    nlohmann::json j;
    j["boost"] = std::to_string(BOOST_VERSION);
    j["zlib"] = zlibVersion();
    j["sqlite"] = sqlite3_libversion();
    j["curl"] = curl_version();
    std::cout << "cppgram_mock cplusplus=" << __cplusplus << " " << j.dump() << "\n";
    return 0;
}
