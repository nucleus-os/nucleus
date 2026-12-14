cmake_minimum_required(VERSION 3.26)
project(WindowsGraphicsControl LANGUAGES CXX)

if(NOT CMAKE_CROSSCOMPILING OR NOT WIN32 OR NOT MSVC)
  message(FATAL_ERROR "Expected a Windows MSVC ABI cross-build")
endif()
set(CMAKE_MSVC_RUNTIME_LIBRARY MultiThreadedDLL)
add_library(graphics STATIC ../D3D12.cpp)
target_compile_features(graphics PRIVATE cxx_std_20)
target_compile_options(graphics PRIVATE /GR- /EHs-c-)
target_compile_definitions(graphics PRIVATE _HAS_EXCEPTIONS=0)
target_include_directories(graphics PRIVATE "${CMAKE_BINARY_DIR}/..")

# Isolate the target archive and native link from Swift's module and runtime inputs.
add_executable(control main.cpp)
target_link_libraries(control PRIVATE "$<LINK_LIBRARY:WHOLE_ARCHIVE,graphics>"
  d3d12 dxgi user32 onecore delayimp dxguid)
