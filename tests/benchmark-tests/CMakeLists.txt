cmake_minimum_required(VERSION 3.16)
project(zcre-ctre-bench CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

include(FetchContent)
FetchContent_Declare(
    ctre
    URL https://github.com/hanickadot/compile-time-regular-expressions/archive/refs/tags/v3.11.0.tar.gz
)
FetchContent_MakeAvailable(ctre)

add_executable(ctre-bench ctre_bench.cpp)
target_link_libraries(ctre-bench PRIVATE ctre)
