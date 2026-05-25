cmake_minimum_required(VERSION 3.20)
project(RSSHTrayApps LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

add_library(rssh_common STATIC
    src/common.cpp
    src/tray_app.cpp
)

target_include_directories(rssh_common PUBLIC src)
target_compile_definitions(rssh_common PUBLIC UNICODE _UNICODE NOMINMAX WIN32_LEAN_AND_MEAN)
target_link_libraries(rssh_common PUBLIC ws2_32 shell32 advapi32 comctl32)

add_executable(rssh-pc1 WIN32 src/rssh_pc1.cpp)
target_link_libraries(rssh-pc1 PRIVATE rssh_common)

add_executable(rssh-pc2 WIN32 src/rssh_pc2.cpp)
target_link_libraries(rssh-pc2 PRIVATE rssh_common)

add_executable(rssh-manual-pc1 WIN32 src/rssh_manual_pc1.cpp)
target_link_libraries(rssh-manual-pc1 PRIVATE rssh_common)
