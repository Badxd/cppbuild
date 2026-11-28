cmake_minimum_required(VERSION 3.20)
project(cppgram_mock LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

find_package(OpenSSL REQUIRED)
find_package(ZLIB REQUIRED)
find_package(SQLite3 REQUIRED)
find_package(CURL REQUIRED)
find_package(Boost REQUIRED COMPONENTS system)
find_package(nlohmann_json REQUIRED)
find_package(Threads REQUIRED)

add_executable(cppgram_mock src/main.cpp)
target_link_libraries(cppgram_mock PRIVATE
    OpenSSL::SSL OpenSSL::Crypto ZLIB::ZLIB SQLite::SQLite3 CURL::libcurl
    Boost::system nlohmann_json::nlohmann_json Threads::Threads)
install(TARGETS cppgram_mock RUNTIME DESTINATION bin)
