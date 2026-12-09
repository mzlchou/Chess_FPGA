cmake_minimum_required(VERSION 3.16)
project(chess_engine CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE Release)
endif()
add_compile_options(-Wall -Wextra)
if(CMAKE_CXX_COMPILER_ID MATCHES "Clang")
  # chess::Board has virtual functions but no virtual destructor; harmless for how we use it.
  add_compile_options(-Wno-delete-non-abstract-non-virtual-dtor)
endif()

# Everything but main() in one library, so the tests link the same code.
add_library(engine_core
  src/game.cpp
  src/sensing.cpp
  src/serial_port.cpp
  src/engine.cpp)
target_include_directories(engine_core PUBLIC src)
target_include_directories(engine_core SYSTEM PUBLIC third_party)

add_executable(chess_engine src/main.cpp)
target_link_libraries(chess_engine PRIVATE engine_core)

enable_testing()
add_executable(test_sensing tests/test_sensing.cpp)
target_link_libraries(test_sensing PRIVATE engine_core)
add_test(NAME sensing COMMAND test_sensing)
