#!/usr/bin/env bash
#
# Builds Path of Building (PoE2) for macOS on Apple Silicon.
#
# SimpleGraphic (the native runtime) is fetched at the version pinned below,
# patched with macos/patches/simplegraphic-macos.patch and built with vcpkg.
#
# Usage: macos/build.sh [options]
#   --dev     Also install the runtime into runtime/ so the repository can be run
#             directly (dev mode), like runtime/Path{space}of{space}Building-PoE2.exe on Windows.
#   --no-app  Don't assemble the .app bundle.
#   --zip     Also create a zip of the .app bundle for distribution.
#   --clean   Remove previous build output (dependencies stay cached by vcpkg).
#
# Output: macos/build/Path of Building-PoE2.app
#
set -euo pipefail

# spell-checker: ignore buildsystems codesign DCMAKE DVCPKG GLFW liblib otool simplegraphic SIMPLEGRAPHIC xcrun

SIMPLEGRAPHIC_REPO=${SIMPLEGRAPHIC_REPO:-https://github.com/PathOfBuildingCommunity/PathOfBuilding-SimpleGraphic.git}
# Keep in step with the Windows DLLs in runtime/ (see the "Update DLLs to SimpleGraphic-..." commits).
SIMPLEGRAPHIC_REF=${SIMPLEGRAPHIC_REF:-v2.5.6}
# Branch the bundled app checks for updates on.
POB_BRANCH=${POB_BRANCH:-master}

APP_NAME="Path of Building-PoE2"
TRIPLET=arm64-osx-pob
DEPLOYMENT_TARGET=11.0

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
MACOS_DIR="$ROOT/macos"
BUILD_DIR="$MACOS_DIR/build"
SG_DIR="$BUILD_DIR/SimpleGraphic"
SG_BUILD="$BUILD_DIR/sg-build"
SG_INSTALL="$BUILD_DIR/sg-install"
VCPKG_INSTALLED="$BUILD_DIR/vcpkg_installed"
DEPS_LIB="$VCPKG_INSTALLED/$TRIPLET/lib"
APP="$BUILD_DIR/$APP_NAME.app"

opt_dev=0
opt_app=1
opt_zip=0
opt_clean=0
for arg in "$@"; do
	case "$arg" in
		--dev) opt_dev=1 ;;
		--no-app) opt_app=0 ;;
		--zip) opt_zip=1 ;;
		--clean) opt_clean=1 ;;
		-h|--help) sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
		*) echo "Unknown option: $arg" >&2; exit 2 ;;
	esac
done

log() { printf '\n==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

# --- Prerequisites ------------------------------------------------------------

[[ $(uname -s) == Darwin ]] || die "this script builds the macOS version and must run on macOS"
[[ $(uname -m) == arm64 ]] || die "only Apple Silicon (arm64) Macs are supported"
xcode-select -p >/dev/null 2>&1 || die "Xcode or the Command Line Tools are required (xcode-select --install)"
for tool in git cmake python3 curl zip unzip tar; do
	command -v "$tool" >/dev/null 2>&1 || die "'$tool' is required (e.g. brew install cmake)"
done

JOBS=$(sysctl -n hw.ncpu)
if command -v ninja >/dev/null 2>&1; then
	GENERATOR=(-G Ninja)
else
	GENERATOR=(-G "Unix Makefiles")
fi

if (( opt_clean )); then
	log "Removing previous build output"
	rm -rf "$SG_BUILD" "$SG_INSTALL" "$VCPKG_INSTALLED" "$APP" "$BUILD_DIR/$APP_NAME" "$BUILD_DIR/$APP_NAME.zip"
fi
mkdir -p "$BUILD_DIR"

# --- SimpleGraphic sources ----------------------------------------------------

log "Fetching SimpleGraphic $SIMPLEGRAPHIC_REF"
if [[ ! -d "$SG_DIR/.git" ]]; then
	git clone --quiet "$SIMPLEGRAPHIC_REPO" "$SG_DIR"
fi
git -C "$SG_DIR" fetch --quiet --tags origin
# Reset to the pinned version; this also drops the patch applied by a previous run.
git -C "$SG_DIR" checkout --quiet --force "$SIMPLEGRAPHIC_REF"
git -C "$SG_DIR" submodule update --quiet --init --recursive --force --depth 1
git -C "$SG_DIR" apply "$MACOS_DIR/patches/simplegraphic-macos.patch"

if [[ ! -x "$SG_DIR/vcpkg/vcpkg" ]]; then
	log "Bootstrapping vcpkg"
	"$SG_DIR/vcpkg/bootstrap-vcpkg.sh"
fi

# --- Build SimpleGraphic and its dependencies -----------------------------------

log "Configuring SimpleGraphic (the first run builds all dependencies, which takes a while)"
cmake -S "$SG_DIR" -B "$SG_BUILD" "${GENERATOR[@]}" \
	-DCMAKE_BUILD_TYPE=Release \
	-DCMAKE_TOOLCHAIN_FILE="$SG_DIR/vcpkg/scripts/buildsystems/vcpkg.cmake" \
	-DVCPKG_TARGET_TRIPLET=$TRIPLET \
	-DVCPKG_HOST_TRIPLET=$TRIPLET \
	-DVCPKG_OVERLAY_TRIPLETS="$MACOS_DIR/triplets" \
	-DVCPKG_INSTALLED_DIR="$VCPKG_INSTALLED" \
	-DCMAKE_OSX_ARCHITECTURES=arm64 \
	-DCMAKE_OSX_DEPLOYMENT_TARGET=$DEPLOYMENT_TARGET \
	-DCMAKE_INSTALL_PREFIX="$SG_INSTALL"

log "Building SimpleGraphic"
cmake --build "$SG_BUILD" --parallel "$JOBS"
rm -rf "$SG_INSTALL"
cmake --install "$SG_BUILD" >/dev/null

log "Building launcher"
xcrun clang -O2 -Wall -arch arm64 -mmacosx-version-min=$DEPLOYMENT_TARGET \
	-o "$BUILD_DIR/$APP_NAME" "$MACOS_DIR/launcher.c" -framework CoreFoundation

# --- Packaging helpers ----------------------------------------------------------

is_macho() { file -b "$1" | grep -q 'Mach-O'; }

# Copies the @rpath dependencies of a binary from vcpkg into a directory, recursively.
copy_deps() {
	local binary=$1 dest=$2 dep name
	while read -r dep; do
		name=${dep#@rpath/}
		[[ -e "$dest/$name" ]] && continue
		[[ -e "$DEPS_LIB/$name" ]] || die "dependency $name of $(basename "$binary") not found in $DEPS_LIB"
		cp -L "$DEPS_LIB/$name" "$dest/$name"
		chmod u+w "$dest/$name"
		copy_deps "$dest/$name" "$dest"
	done < <(otool -L "$binary" | tail -n +2 | awk '{print $1}' | grep '^@rpath/' || true)
}

# Installs SimpleGraphic, the Lua C modules and all of their dependencies into a directory.
stage_libraries() {
	local dest=$1 f
	mkdir -p "$dest"
	cp "$SG_INSTALL/libSimpleGraphic.dylib" "$SG_INSTALL"/*.so "$dest/"
	for f in "$dest/libSimpleGraphic.dylib" "$dest"/*.so; do
		copy_deps "$f" "$dest"
	done

	# GLFW loads ANGLE as libEGL.dylib/libGLESv2.dylib; vcpkg names them liblibEGL_angle.dylib etc.
	local from to
	for pair in liblibEGL_angle:libEGL liblibGLESv2_angle:libGLESv2; do
		from=${pair%%:*}.dylib
		to=${pair##*:}.dylib
		[[ -e "$dest/$from" ]] || continue
		mv "$dest/$from" "$dest/$to"
		install_name_tool -id "@rpath/$to" "$dest/$to" 2>/dev/null
		for f in "$dest"/*.dylib "$dest"/*.so; do
			install_name_tool -change "@rpath/$from" "@rpath/$to" "$f" 2>/dev/null
		done
	done

	# Everything is resolved relative to the directory the libraries are in.
	for f in "$dest"/*.dylib "$dest"/*.so; do
		if ! otool -l "$f" | awk '$1 == "cmd" && $2 == "LC_RPATH" { getline; getline; print $2 }' | grep -qx '@loader_path'; then
			install_name_tool -add_rpath @loader_path "$f" 2>/dev/null
		fi
		codesign --force --sign - "$f" 2>/dev/null
	done
}

# --- Development runtime ----------------------------------------------------------

if (( opt_dev )); then
	log "Installing development runtime into runtime/"
	# Only macOS files use these extensions in runtime/ (Windows uses .dll), so stale ones can be cleared.
	rm -f "$ROOT/runtime"/*.dylib "$ROOT/runtime"/*.so
	stage_libraries "$ROOT/runtime"
	cp "$BUILD_DIR/$APP_NAME" "$ROOT/runtime/$APP_NAME"
	codesign --force --sign - "$ROOT/runtime/$APP_NAME" 2>/dev/null
fi

# --- Application bundle ---------------------------------------------------------

if (( opt_app )); then
	log "Assembling $APP_NAME.app"
	rm -rf "$APP"
	contents="$APP/Contents"
	resources="$contents/Resources"
	mkdir -p "$contents/MacOS" "$contents/Frameworks" "$resources"

	cp "$BUILD_DIR/$APP_NAME" "$contents/MacOS/$APP_NAME"
	stage_libraries "$contents/Frameworks"

	# Program files, mirroring what manifest.cfg ships for the default, program, tree and runtime parts.
	cp -R "$ROOT/src/." "$resources/"
	rm -rf "$resources/Export" "$resources/Builds" "$resources/Update"
	rm -f "$resources"/{HeadlessWrapper.lua,LaunchInstall.lua,Settings.xml,_SimpleGraphic.def.lua,luacov.stats.out,poe_api_response.json}
	rm -f "$resources"/Data/TimelessJewelData/*.bin
	find "$resources" \( -name '*.cfg' -o -name '.DS_Store' \) -delete
	find "$resources/TreeData" \( -name '*.scm' -o -name 'export_lines.bat' -o -name 'log_lines_extract.txt' -o -name 'missingStats.txt' \) -delete
	mkdir -p "$resources/lua" "$resources/SimpleGraphic"
	cp -R "$ROOT/runtime/lua/." "$resources/lua/"
	rm -f "$resources/lua/lua-profiler.lua" "$resources/lua/debugger.lua"
	cp -R "$ROOT/runtime/SimpleGraphic/Fonts" "$resources/SimpleGraphic/"
	cp "$ROOT/changelog.txt" "$ROOT/help.txt" "$ROOT/LICENSE.md" "$resources/"

	# An installed manifest identifies the platform and branch for the updater, and turns off dev mode.
	version=$(sed -n 's/.*<Version number="\([^"]*\)".*/\1/p' "$ROOT/manifest.xml" | head -n 1)
	[[ -n "$version" ]] || die "could not read the version from manifest.xml"
	sed "s|<Version number=\"$version\" */>|<Version number=\"$version\" branch=\"$POB_BRANCH\" platform=\"macos\" />|" \
		"$ROOT/manifest.xml" > "$resources/manifest.xml"
	grep -q 'platform="macos"' "$resources/manifest.xml" || die "could not set the platform in manifest.xml"
	# Keeps settings and builds in ~/Library/Application Support instead of inside the bundle.
	: > "$resources/installed.cfg"

	cp "$MACOS_DIR/PathOfBuilding.icns" "$resources/"
	sed "s/@VERSION@/$version/g" "$MACOS_DIR/Info.plist" > "$contents/Info.plist"
	printf 'APPL????' > "$contents/PkgInfo"

	codesign --force --sign - "$APP"
	echo "Built $APP (version $version)"

	if (( opt_zip )); then
		log "Creating zip"
		rm -f "$BUILD_DIR/$APP_NAME.zip"
		ditto -c -k --keepParent "$APP" "$BUILD_DIR/$APP_NAME.zip"
		echo "Built $BUILD_DIR/$APP_NAME.zip"
	fi
fi
