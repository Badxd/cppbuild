cmake_minimum_required(VERSION 3.20)
project(example_worker LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

find_package(Threads REQUIRED)

add_executable(example_worker src/main.cpp)
target_link_libraries(example_worker PRIVATE Threads::Threads)

# install() rules are picked up by the buildpack (cmake --install into .heroku/cpp/install)
install(TARGETS example_worker RUNTIME DESTINATION bin)
