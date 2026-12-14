# The upstream Windows finder assumes a DLL. This probe links static archives.
add_library(dispatch STATIC IMPORTED GLOBAL)
set_target_properties(dispatch PROPERTIES
  IMPORTED_LOCATION "${GAMES_DISPATCH}/lib/dispatch.lib"
  INTERFACE_INCLUDE_DIRECTORIES "${GAMES_DISPATCH}/include"
  INTERFACE_COMPILE_DEFINITIONS "$<$<COMPILE_LANGUAGE:C,CXX>:dispatch_STATIC>"
  INTERFACE_LINK_LIBRARIES "${GAMES_DISPATCH}/lib/BlocksRuntime.lib")
