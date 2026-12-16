cmake_minimum_required(VERSION 3.22)
project(LayoutReference LANGUAGES C CXX)

# Build each provider separately. Both export the same NitroLayout symbols.
add_subdirectory("${PACKAGES}/nitro-ui-layout" common)
add_subdirectory("${PACKAGES}/nitro-ui-layout-${ENGINE}" provider)
if(ENGINE STREQUAL "starlight" AND CMAKE_SYSTEM_NAME STREQUAL "Linux")
    # Lynx's vector and string headers use uint8_t without including stdint.h.
    target_compile_options(NitroLayoutStarlight PRIVATE -include stdint.h)
endif()
add_executable(layout-provider main.cpp)
target_compile_features(layout-provider PRIVATE cxx_std_20)
target_link_libraries(layout-provider PRIVATE NitroLayoutProvider)
