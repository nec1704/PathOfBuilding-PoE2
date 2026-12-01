# vcpkg triplet for the macOS (Apple Silicon) build of SimpleGraphic.
# Dependencies are built as shared libraries so that SimpleGraphic and the Lua C
# modules share a single LuaJIT, like the DLLs do on Windows.
set(VCPKG_TARGET_ARCHITECTURE arm64)
set(VCPKG_CRT_LINKAGE dynamic)
set(VCPKG_LIBRARY_LINKAGE dynamic)
set(VCPKG_CMAKE_SYSTEM_NAME Darwin)
set(VCPKG_OSX_ARCHITECTURES arm64)
set(VCPKG_OSX_DEPLOYMENT_TARGET 11.0)
set(VCPKG_BUILD_TYPE release)
