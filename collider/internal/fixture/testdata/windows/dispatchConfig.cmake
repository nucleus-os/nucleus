# The upstream Windows finder assumes a DLL. This probe links static archives.
add_library(dispatch STATIC IMPORTED GLOBAL)
set_target_properties(dispatch PROPERTIES
  IMPORTED_LOCATION "${GAMES_DISPATCH_BUILD}/src/dispatch.lib"
  INTERFACE_INCLUDE_DIRECTORIES "${GAMES_DISPATCH_SOURCE};${GAMES_DISPATCH_SOURCE}/src/BlocksRuntime"
  INTERFACE_COMPILE_DEFINITIONS "$<$<COMPILE_LANGUAGE:C,CXX>:dispatch_STATIC>"
  INTERFACE_LINK_LIBRARIES "${GAMES_DISPATCH_BUILD}/src/BlocksRuntime/BlocksRuntime.lib")
