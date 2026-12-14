#!/bin/bash

# Build x86_64 macOS binaries of qpdf, ghostscript and checkbashisms
# for r-lib/actions/setup-r. Homebrew does not have x86_64 bottles any
# more, so `brew install` would compile them from source on the
# x86_64 GitHub runners. See https://github.com/r-lib/actions/issues/1129
#
# Runs on an arm64 Mac with Rosetta 2 (or on an x86_64 Mac). The
# result is `macos-utils-x86_64.tar.gz` in the current directory, to be
# extracted into /opt/r-lib/macos-utils.
#
# pkg-config is not built here, the runner images already have pkgconf.

set -euo pipefail

if [[ "$(uname -m)" != "x86_64" ]]; then
  exec arch -x86_64 /bin/bash "$0" "$@"
fi

QPDF_VERSION=12.4.3
ZLIB_VERSION=1.4
JPEG_VERSION=3.2.1
GS_VERSION=10.08.1
DEVSCRIPTS_VERSION=2.26.18

PREFIX=/opt/r-lib/macos-utils
OUT="$(pwd)/macos-utils-x86_64.tar.gz"
WORK="${WORK:-$(mktemp -d "${TMPDIR:-/tmp}/macos-utils.XXXXXX")}"
SRC="$WORK/src"
DEPS="$WORK/deps"
STAGE="$WORK/stage"
mkdir -p "$SRC" "$DEPS" "$STAGE$PREFIX/bin" "$STAGE$PREFIX/share/licenses"

# cmake is the only tool we take from outside the system dirs
CMAKE="$(command -v cmake || true)"
if [[ -z "$CMAKE" ]]; then
  for c in /opt/homebrew/bin/cmake /usr/local/bin/cmake; do
    if [[ -x "$c" ]]; then CMAKE="$c"; break; fi
  done
fi
if [[ -z "$CMAKE" ]]; then
  echo "cmake is needed" >&2
  exit 1
fi

# Keep Homebrew and other local libraries out of the build
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
unset PKG_CONFIG_PATH PKG_CONFIG_LIBDIR CPATH C_INCLUDE_PATH \
  CPLUS_INCLUDE_PATH LIBRARY_PATH DYLD_LIBRARY_PATH CFLAGS CXXFLAGS \
  LDFLAGS CPPFLAGS
export MACOSX_DEPLOYMENT_TARGET=11.0
export CC="clang -arch x86_64"
export CXX="clang++ -arch x86_64"
NCPU="$(sysctl -n hw.ncpu)"

fetch() {
  local url="$1" file="$SRC/$(basename "$1")"
  if [[ ! -f "$file" ]]; then
    curl -fsSL -o "$file.tmp" "$url"
    mv "$file.tmp" "$file"
  fi
  tar xf "$file" -C "$SRC"
}

echo "==> zlib $ZLIB_VERSION"
fetch "https://github.com/madler/zlib/releases/download/v$ZLIB_VERSION/zlib-$ZLIB_VERSION.tar.gz"
(
  cd "$SRC/zlib-$ZLIB_VERSION"
  ./configure --static --prefix="$DEPS"
  make -j"$NCPU"
  make install
)

echo "==> libjpeg-turbo $JPEG_VERSION"
fetch "https://github.com/libjpeg-turbo/libjpeg-turbo/releases/download/$JPEG_VERSION/libjpeg-turbo-$JPEG_VERSION.tar.gz"
(
  cd "$SRC/libjpeg-turbo-$JPEG_VERSION"
  "$CMAKE" -S . -B build \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_ARCHITECTURES=x86_64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$MACOSX_DEPLOYMENT_TARGET" \
    -DCMAKE_INSTALL_PREFIX="$DEPS" \
    -DCMAKE_INSTALL_LIBDIR=lib \
    -DENABLE_SHARED=OFF \
    -DENABLE_STATIC=ON \
    -DWITH_TURBOJPEG=OFF \
    -DWITH_SIMD=OFF
  "$CMAKE" --build build -j"$NCPU"
  "$CMAKE" --install build
)

echo "==> qpdf $QPDF_VERSION"
fetch "https://github.com/qpdf/qpdf/releases/download/v$QPDF_VERSION/qpdf-$QPDF_VERSION.tar.gz"
(
  cd "$SRC/qpdf-$QPDF_VERSION"
  "$CMAKE" -S . -B build \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_ARCHITECTURES=x86_64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$MACOSX_DEPLOYMENT_TARGET" \
    -DCMAKE_INSTALL_PREFIX="$PREFIX" \
    -DCMAKE_PREFIX_PATH="$DEPS" \
    -DCMAKE_FIND_FRAMEWORK=NEVER \
    -DZLIB_ROOT="$DEPS" \
    -DZLIB_USE_STATIC_LIBS=ON \
    -DJPEG_INCLUDE_DIR="$DEPS/include" \
    -DJPEG_LIBRARY="$DEPS/lib/libjpeg.a" \
    -DBUILD_SHARED_LIBS=OFF \
    -DBUILD_STATIC_LIBS=ON \
    -DREQUIRE_CRYPTO_NATIVE=ON \
    -DUSE_IMPLICIT_CRYPTO=OFF \
    -DBUILD_DOC=OFF \
    -DINSTALL_EXAMPLES=OFF \
    -DINSTALL_MANUAL=OFF
  "$CMAKE" --build build -j"$NCPU"
  cp build/qpdf/qpdf "$STAGE$PREFIX/bin/"
  cp LICENSE.txt "$STAGE$PREFIX/share/licenses/qpdf-LICENSE.txt"
  cp NOTICE.md "$STAGE$PREFIX/share/licenses/qpdf-NOTICE.md" 2>/dev/null || true
)

echo "==> ghostscript $GS_VERSION"
GS_TAG="gs$(echo "$GS_VERSION" | tr -d .)"
fetch "https://github.com/ArtifexSoftware/ghostpdl-downloads/releases/download/$GS_TAG/ghostscript-$GS_VERSION.tar.gz"
(
  cd "$SRC/ghostscript-$GS_VERSION"
  # Remove the bundled sources we do not want, so configure does not
  # pick them up. Everything else (zlib, jpeg, png, freetype, lcms2,
  # openjpeg, ...) is built from the bundled copies.
  rm -rf tesseract leptonica
  ./configure \
    --prefix="$PREFIX" \
    --without-x \
    --disable-cups \
    --disable-dbus \
    --disable-gtk \
    --disable-fontconfig \
    --without-libpaper \
    --without-tesseract \
    --without-libidn \
    --without-pdftoraster \
    --without-ijs \
    --without-versioned-path
  make -j"$NCPU"
  cp bin/gs "$STAGE$PREFIX/bin/"
  cp LICENSE "$STAGE$PREFIX/share/licenses/ghostscript-LICENSE"
)

echo "==> checkbashisms (devscripts $DEVSCRIPTS_VERSION)"
fetch "https://deb.debian.org/debian/pool/main/d/devscripts/devscripts_$DEVSCRIPTS_VERSION.tar.xz"
(
  cd "$SRC/devscripts"
  sed -e "s/###VERSION###/$DEVSCRIPTS_VERSION/" \
    -e '1s|^#!.*|#!/usr/bin/env perl|' \
    scripts/checkbashisms.pl > "$STAGE$PREFIX/bin/checkbashisms"
  chmod 755 "$STAGE$PREFIX/bin/checkbashisms"
  cp COPYING "$STAGE$PREFIX/share/licenses/devscripts-COPYING"
)

cat > "$STAGE$PREFIX/VERSIONS" <<EOF
qpdf $QPDF_VERSION (zlib $ZLIB_VERSION, libjpeg-turbo $JPEG_VERSION)
ghostscript $GS_VERSION
checkbashisms $DEVSCRIPTS_VERSION
macOS deployment target $MACOSX_DEPLOYMENT_TARGET
EOF

echo "==> checks"
for b in qpdf gs; do
  f="$STAGE$PREFIX/bin/$b"
  file "$f"
  file "$f" | grep -q "x86_64" || { echo "$b is not x86_64" >&2; exit 1; }
  otool -l "$f" | grep -A4 LC_BUILD_VERSION | grep minos
  otool -L "$f"
  if otool -L "$f" | tail -n +2 | grep -vE '^\s+/(usr/lib|System/Library)/'; then
    echo "$b links to non-system libraries" >&2
    exit 1
  fi
done
"$STAGE$PREFIX/bin/qpdf" --version | head -1
"$STAGE$PREFIX/bin/gs" --version
"$STAGE$PREFIX/bin/checkbashisms" --version | head -1

tar czf "$OUT" --uid 0 --gid 0 --uname root --gname wheel -C "$STAGE$PREFIX" .
echo "==> $OUT"
tar tzf "$OUT"
