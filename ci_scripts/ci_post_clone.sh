#!/usr/bin/env bash
set -euo pipefail

# Works both in Xcode Cloud (CI_PRIMARY_REPOSITORY_PATH) and locally
REPO_ROOT="${CI_PRIMARY_REPOSITORY_PATH:-$(cd "$(dirname "$0")/.." && pwd)}"
FINAL_PREFIX="$REPO_ROOT/ThirdParty"

# Stage builds in a space-free /tmp path (autotools/libtool breaks on spaces)
BUILD_DIR="$(mktemp -d /tmp/kinect-deps.XXXXXX)"
STAGE_PREFIX="$BUILD_DIR/stage"
trap 'rm -rf "$BUILD_DIR"' EXIT

# Auto-detect MACOSX_DEPLOYMENT_TARGET from the Host App target (defaults to 14.0)
DETECTED_TARGET=$(xcodebuild \
  -project "$REPO_ROOT/KinectV2NativeMacCam.xcodeproj" \
  -target KinectV2NativeMacCam \
  -configuration Release \
  -showBuildSettings 2>/dev/null \
  | awk -F' = ' '/^[[:space:]]*MACOSX_DEPLOYMENT_TARGET =/ { print $2; exit }' || true)

TARGET_VERSION="${DEPLOYMENT_TARGET:-${DETECTED_TARGET:-14.0}}"
if [[ "$TARGET_VERSION" != *.* ]]; then
  TARGET_VERSION="${TARGET_VERSION}.0"
fi
export MACOSX_DEPLOYMENT_TARGET="$TARGET_VERSION"
echo "==> Targeting macOS $MACOSX_DEPLOYMENT_TARGET (universal arm64 + x86_64)"

# Ensure Homebrew is on PATH (preinstalled in Xcode Cloud)
eval "$(/opt/homebrew/bin/brew shellenv 2>/dev/null || /usr/local/bin/brew shellenv)"
export HOMEBREW_NO_AUTO_UPDATE=1

# Install build-time tools only (not linked into the app)
for tool in cmake ninja pkg-config nasm; do
  brew list "$tool" >/dev/null 2>&1 || brew install "$tool"
done

NCPU="$(sysctl -n hw.ncpu)"
mkdir -p "$STAGE_PREFIX"

echo "==> 1/3 Building universal libusb (macOS $MACOSX_DEPLOYMENT_TARGET)..."
cd "$BUILD_DIR"
curl -fsSL https://github.com/libusb/libusb/releases/download/v1.0.30/libusb-1.0.30.tar.bz2 | tar xj
cd libusb-1.0.30
CFLAGS="-O2 -arch arm64 -arch x86_64 -mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET" \
LDFLAGS="-arch arm64 -arch x86_64 -mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET" \
./configure \
  --prefix="$STAGE_PREFIX" \
  --disable-dependency-tracking \
  --disable-static \
  --enable-shared
make -j"$NCPU"
make install
install_name_tool -id "@rpath/libusb-1.0.0.dylib" "$STAGE_PREFIX/lib/libusb-1.0.0.dylib"

echo "==> 2/3 Building universal libjpeg-turbo (macOS $MACOSX_DEPLOYMENT_TARGET via lipo)..."
cd "$BUILD_DIR"
curl -fsSL https://github.com/libjpeg-turbo/libjpeg-turbo/releases/download/3.2.2/libjpeg-turbo-3.2.2.tar.gz | tar xz

cmake -S libjpeg-turbo-3.2.2 -B build-tj-arm64 -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET="$MACOSX_DEPLOYMENT_TARGET" \
  -DCMAKE_INSTALL_PREFIX="$BUILD_DIR/tj-arm64" \
  -DCMAKE_MACOSX_RPATH=ON \
  -DCMAKE_INSTALL_NAME_DIR="@rpath" \
  -DENABLE_SHARED=ON \
  -DENABLE_STATIC=OFF
cmake --build build-tj-arm64
cmake --install build-tj-arm64

cmake -S libjpeg-turbo-3.2.2 -B build-tj-x86_64 -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_ARCHITECTURES=x86_64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET="$MACOSX_DEPLOYMENT_TARGET" \
  -DCMAKE_ASM_NASM_COMPILER="$(command -v nasm)" \
  -DCMAKE_INSTALL_PREFIX="$BUILD_DIR/tj-x86_64" \
  -DCMAKE_MACOSX_RPATH=ON \
  -DCMAKE_INSTALL_NAME_DIR="@rpath" \
  -DENABLE_SHARED=ON \
  -DENABLE_STATIC=OFF
cmake --build build-tj-x86_64
cmake --install build-tj-x86_64

# Install headers, symlinks, and pkgconfig from arm64, then replace dylibs with fat binaries
cmake --install build-tj-arm64 --prefix "$STAGE_PREFIX"
for base in libturbojpeg libjpeg; do
  ARM_LIB=$(find "$BUILD_DIR/tj-arm64/lib" -maxdepth 1 -type f -name "${base}.*.dylib" | head -n 1)
  X86_LIB=$(find "$BUILD_DIR/tj-x86_64/lib" -maxdepth 1 -type f -name "${base}.*.dylib" | head -n 1)
  if [ -n "$ARM_LIB" ] && [ -n "$X86_LIB" ]; then
    lipo -create "$ARM_LIB" "$X86_LIB" -output "$STAGE_PREFIX/lib/$(basename "$ARM_LIB")"
  fi
done

echo "==> 3/3 Building universal libfreenect2-metal (macOS $MACOSX_DEPLOYMENT_TARGET)..."
cd "$BUILD_DIR"
git clone --depth 1 https://github.com/hbmartin/libfreenect2-metal.git src
PKG_CONFIG_PATH="$STAGE_PREFIX/lib/pkgconfig" \
cmake -S src -B build-freenect2 -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX="$STAGE_PREFIX" \
  -DCMAKE_PREFIX_PATH="$STAGE_PREFIX" \
  -DCMAKE_OSX_ARCHITECTURES="arm64;x86_64" \
  -DCMAKE_OSX_DEPLOYMENT_TARGET="$MACOSX_DEPLOYMENT_TARGET" \
  -DCMAKE_MACOSX_RPATH=ON \
  -DCMAKE_INSTALL_NAME_DIR="@rpath" \
  -DLibUSB_INCLUDE_DIR="$STAGE_PREFIX/include/libusb-1.0" \
  -DLibUSB_INCLUDE_DIRS="$STAGE_PREFIX/include/libusb-1.0" \
  -DLibUSB_LIBRARY="$STAGE_PREFIX/lib/libusb-1.0.dylib" \
  -DLibUSB_LIBRARIES="$STAGE_PREFIX/lib/libusb-1.0.dylib" \
  -DTurboJPEG_INCLUDE_DIR="$STAGE_PREFIX/include" \
  -DTurboJPEG_INCLUDE_DIRS="$STAGE_PREFIX/include" \
  -DTurboJPEG_LIBRARY="$STAGE_PREFIX/lib/libturbojpeg.dylib" \
  -DTurboJPEG_LIBRARIES="$STAGE_PREFIX/lib/libturbojpeg.dylib" \
  -DENABLE_METAL=ON \
  -DENABLE_OPENGL=OFF \
  -DENABLE_OPENCL=OFF \
  -DENABLE_VIDEOTOOLBOX=OFF \
  -DENABLE_CUDA=OFF \
  -DENABLE_VAAPI=OFF \
  -DBUILD_EXAMPLES=OFF
cmake --build build-freenect2
cmake --install build-freenect2

echo "==> Populating ThirdParty/ (matching setup_deps.sh layout)..."
rm -rf "$FINAL_PREFIX"
mkdir -p "$FINAL_PREFIX/include" "$FINAL_PREFIX/lib"

cp -R "$STAGE_PREFIX/include/libfreenect2" "$FINAL_PREFIX/include/"
cp -L "$STAGE_PREFIX/lib/libfreenect2.0.4.dylib" "$FINAL_PREFIX/lib/libfreenect2.0.4.dylib"
cp -L "$STAGE_PREFIX/lib/libusb-1.0.0.dylib" "$FINAL_PREFIX/lib/libusb-1.0.0.dylib"
cp -L "$STAGE_PREFIX/lib/libturbojpeg.0.dylib" "$FINAL_PREFIX/lib/libturbojpeg.0.dylib"

# Rewrite install names for portable app-bundle loading (handles fat binaries safely)
for dylib in "$FINAL_PREFIX"/lib/*.dylib; do
  chmod u+w "$dylib"
  name="$(basename "$dylib")"
  install_name_tool -id "@rpath/$name" "$dylib"

  while IFS= read -r dep; do
    dep_name="$(basename "$dep")"
    install_name_tool -change "$dep" "@loader_path/$dep_name" "$dylib"
  done < <(otool -arch arm64 -L "$dylib" \
    | awk 'NR>2 {print $1}' \
    | grep -vE '^(/System/Library/|/usr/lib/)' || true)

  codesign --force --sign - "$dylib"
done

echo "==> Verifying architectures, load paths, and minimum macOS version ($MACOSX_DEPLOYMENT_TARGET):"
for lib in libusb-1.0.0.dylib libturbojpeg.0.dylib libfreenect2.0.4.dylib; do
  LIB_PATH="$FINAL_PREFIX/lib/$lib"
  ARCHS=$(lipo -archs "$LIB_PATH")
  echo "  $lib: archs=[$ARCHS]"
  for arch in arm64 x86_64; do
    MINOS=$(otool -arch "$arch" -l "$LIB_PATH" | awk '/cmd LC_BUILD_VERSION/{f=1} f && /minos/{print $2; exit}')
    echo "    $arch minos=$MINOS"
    if [ "$MINOS" != "$MACOSX_DEPLOYMENT_TARGET" ]; then
      echo "ERROR: $lib ($arch) built with minos $MINOS instead of $MACOSX_DEPLOYMENT_TARGET" >&2
      exit 1
    fi
  done
done

echo "==> libfreenect2.0.4.dylib dependencies:"
otool -arch arm64 -L "$FINAL_PREFIX/lib/libfreenect2.0.4.dylib"
