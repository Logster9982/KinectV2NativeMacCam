#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK_DIR="$(mktemp -d /tmp/freenect2-build.XXXXXX)"
trap 'rm -rf "$WORK_DIR"' EXIT

Echo "This downloader only uses 

echo "Running Arm/X86 downloader for dependencies"
echo ""

# Verify required build tools
for tool in brew cmake ninja pkg-config; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "Missing '$tool'. Install prerequisites with:"
    echo "  brew install cmake pkg-config ninja libusb jpeg-turbo"
    exit 1
  fi
done

echo "Cloning and building libfreenect2-metal..."
git clone --depth 1 https://github.com/hbmartin/libfreenect2-metal.git "$WORK_DIR/src"

cmake -S "$WORK_DIR/src" -B "$WORK_DIR/build" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX="$WORK_DIR/install" \
  -DENABLE_METAL=ON \
  -DENABLE_OPENGL=OFF \
  -DENABLE_OPENCL=OFF \
  -DENABLE_VIDEOTOOLBOX=OFF

cmake --build "$WORK_DIR/build"
cmake --install "$WORK_DIR/build"

# Populate ThirdParty/
rm -rf "$REPO_ROOT/ThirdParty"
mkdir -p "$REPO_ROOT/ThirdParty/include" "$REPO_ROOT/ThirdParty/lib"

cp -R "$WORK_DIR/install/include/libfreenect2" "$REPO_ROOT/ThirdParty/include/"
cp -L "$WORK_DIR/install/lib/libfreenect2.0.4.dylib" "$REPO_ROOT/ThirdParty/lib/libfreenect2.0.4.dylib"
chmod u+w "$REPO_ROOT/ThirdParty/lib/libfreenect2.0.4.dylib"

# Bundle Homebrew dependencies referenced by libfreenect2
while IFS= read -r dep; do
  dep_name="$(basename "$dep")"
  cp -L "$dep" "$REPO_ROOT/ThirdParty/lib/$dep_name"
  chmod u+w "$REPO_ROOT/ThirdParty/lib/$dep_name"
done < <(otool -L "$REPO_ROOT/ThirdParty/lib/libfreenect2.0.4.dylib" \
  | awk 'NR>2 {print $1}' \
  | grep -E '^(/opt/homebrew|/usr/local)' || true)

# Rewrite install names for portable app-bundle loading
for dylib in "$REPO_ROOT"/ThirdParty/lib/*.dylib; do
  name="$(basename "$dylib")"
  install_name_tool -id "@rpath/$name" "$dylib"

  while IFS= read -r dep; do
    dep_name="$(basename "$dep")"
    install_name_tool -change "$dep" "@loader_path/$dep_name" "$dylib"
  done < <(otool -L "$dylib" \
    | awk 'NR>2 {print $1}' \
    | grep -E '^(/opt/homebrew|/usr/local)' || true)

  codesign --force --sign - "$dylib"
done

echo "Done! ThirdParty/ is ready. Open KinectV2NativeMacCam.xcodeproj in Xcode and press Cmd+R."

