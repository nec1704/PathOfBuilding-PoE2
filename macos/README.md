# Path of Building (PoE2) on macOS

<!-- spell-checker: ignore simplegraphic SIMPLEGRAPHIC -->

Native build for Apple Silicon Macs (arm64, macOS 11 or later).

Path of Building's Lua code is cross-platform. The native part is
[SimpleGraphic](https://github.com/PathOfBuildingCommunity/PathOfBuilding-SimpleGraphic),
which ships in `runtime/` as Windows DLLs. `build.sh` builds SimpleGraphic for
macOS from source. It renders through ANGLE on Metal, like on Windows where
ANGLE runs on Direct3D 11.

## Requirements

* An Apple Silicon Mac
* Xcode (or the Command Line Tools: `xcode-select --install`)
* CMake: `brew install cmake`

The first build compiles all dependencies with vcpkg (ANGLE, LuaJIT, curl, ...),
which takes a while. Later builds reuse vcpkg's binary cache in `~/.cache/vcpkg`.

## Building

```sh
./macos/build.sh          # builds macos/build/Path of Building-PoE2.app
./macos/build.sh --dev    # also installs the runtime into runtime/ for development
./macos/build.sh --zip    # also zips the app for distribution
```

### Development installation

After `./macos/build.sh --dev`, run the repository directly:

```sh
./runtime/Path\ of\ Building-PoE2
```

This works like `runtime/Path{space}of{space}Building-PoE2.exe` on Windows: dev
mode is on, and settings and builds are stored in `src/`. The macOS files sit
next to the Windows ones in `runtime/` (`*.dylib`, `*.so` and the launcher) and
are ignored by git.

### App bundle

`Path of Building-PoE2.app` holds the Lua scripts and runtime data in
`Contents/Resources`, and SimpleGraphic and its libraries in
`Contents/Frameworks`. Settings and builds are stored in
`~/Library/Application Support/Path of Building (PoE2)/`.

The app is ad-hoc signed, not notarized. If you copy it to another Mac, Gatekeeper
will block it the first time: right-click the app and choose Open, or run
`xattr -dr com.apple.quarantine "Path of Building-PoE2.app"`.

In-app updates are turned off in the macOS build for now. They download from the
main repository, which doesn't include macOS support yet, so applying one would
replace the app's macOS changes. To update, pull the latest changes and run
`./macos/build.sh` again. (`src/UpdateCheck.lua` already handles macOS, for
when updates can be turned on: it never downloads native files and updates the
rest in place.)

## How it works

* `launcher.c` is the counterpart of the Windows launcher
  ([PathOfBuilding-Launcher](https://github.com/PathOfBuildingCommunity/PathOfBuilding-Launcher)).
  It finds `Launch.lua`, loads `libSimpleGraphic.dylib` and calls its
  `RunLuaFileAsWin` entry point.
* `patches/simplegraphic-macos.patch` holds the changes SimpleGraphic needs on
  macOS (build fixes, Metal, paths, keyboard and scrolling). `build.sh` applies
  it to the SimpleGraphic version pinned in `SIMPLEGRAPHIC_REF`, which should
  match the DLLs in `runtime/`. The patch is meant to be sent upstream.
* `triplets/arm64-osx-pob.cmake` builds the dependencies as shared libraries,
  so SimpleGraphic and the Lua C modules (`lcurl.so`, `socket.so`, ...) share one
  LuaJIT.

## macOS specifics

* Command works as Ctrl, so the usual shortcuts work (Cmd+C, Cmd+V, Cmd+Z, ...).
  Ctrl still works too.
* Trackpad scrolling is turned into mouse wheel steps.
* The default path for exporting to the in-game BuildPlanner is
  `~/Documents/My Games/Path of Exile 2/BuildPlanner/`, the same layout as on
  Windows. Change it in the export dialog if your game client uses another folder.
