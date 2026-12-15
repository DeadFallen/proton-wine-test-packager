#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

: "${ANDROID_NDK_HOME:=$HOME/Android/Sdk/ndk/27.3.13750724}"
: "${LLVM_MINGW_ROOT:=$HOME/toolchains/llvm-mingw-20250920-ucrt-ubuntu-22.04-x86_64}"
: "${TERMUXFS_ROOT:=$HOME/termuxfs/aarch64/data/data/com.termux/files/usr}"
: "${WINLATOR_IMAGEFS_ROOT:=$HOME/winlator-imagefs}"
: "${WINLATOR_INSTALL_DIR:=$HOME/winlator-wine-install}"
: "${WINLATOR_OUTPUT_DIR:=$HOME/winlator-wine-output}"
: "${ANDROID_API:=35}"

TOOLCHAIN="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/bin"
LLVM_MINGW_BIN="$LLVM_MINGW_ROOT/bin"
TARGET="aarch64-linux-android$ANDROID_API"
RUNTIME_LIBDIR="$WINLATOR_IMAGEFS_ROOT/usr/lib"
RUNTIME_LINK_DIR="$HOME/winlator-runtime-link"
PKG_CONFIG_OVERLAY="$HOME/winlator-pkgconfig"

fail() { echo "ERROR: $*" >&2; exit 1; }
need_dir() { [[ -d "$1" ]] || fail "missing directory: $1"; }
need_file() { [[ -f "$1" ]] || fail "missing file: $1"; }

need_file "$TOOLCHAIN/$TARGET-clang"
need_file "$LLVM_MINGW_BIN/clang"
need_dir "$TERMUXFS_ROOT/include"
need_dir "$TERMUXFS_ROOT/lib/pkgconfig"
need_dir "$RUNTIME_LIBDIR"

# Verify this is the Winlator 5.0 ImageFs runtime, not a generic Termux sysroot.
for lib in libpulse.so libSDL2-2.0.so libfontconfig.so.1 libfreetype.so.6 libvulkan.so.1 libandroid-sysvshm.so; do
    need_file "$RUNTIME_LIBDIR/$lib"
done

mkdir -p "$RUNTIME_LINK_DIR" "$PKG_CONFIG_OVERLAY"
rm -f "$RUNTIME_LINK_DIR"/* "$PKG_CONFIG_OVERLAY"/*

link_runtime() {
    local link_name="$1"; shift
    local candidate
    for candidate in "$@"; do
        if [[ -e "$RUNTIME_LIBDIR/$candidate" ]]; then
            ln -sfn "$RUNTIME_LIBDIR/$candidate" "$RUNTIME_LINK_DIR/$link_name"
            return 0
        fi
    done
    return 1
}

# Runtime ImageFs ships SONAME files; expose linker names without copying or
# bundling any of its libraries into the component.
link_runtime libpulse.so libpulse.so libpulse.so.0
link_runtime libSDL2-2.0.so libSDL2-2.0.so libSDL2-2.0.so.0
link_runtime libSDL2.so libSDL2-2.0.so
link_runtime libfontconfig.so libfontconfig.so.1 libfontconfig.so.1.15.0
link_runtime libfreetype.so libfreetype.so.6 libfreetype.so.6.20.2
link_runtime libasound.so libasound.so.2 libasound.so.2.0.0 || true
link_runtime libX11.so libX11.so.6 libX11.so.6.4.0 || true
link_runtime libXext.so libXext.so.6 libXext.so.6.4.0 || true
link_runtime libXrender.so libXrender.so.1 libXrender.so.1.3.0 || true
link_runtime libXfixes.so libXfixes.so.3 libXfixes.so.3.1.0 || true
link_runtime libXrandr.so libXrandr.so.2 libXrandr.so.2.2.0 || true
link_runtime libvulkan.so libvulkan.so.1 libvulkan.so.1.4.315
link_runtime libandroid-sysvshm.so libandroid-sysvshm.so
link_runtime libXcursor.so libXcursor.so.1 libXcursor.so.1.0.2 || true
link_runtime libXi.so libXi.so.6 libXi.so.6.1.0 || true

# Keep headers from the Android build sysroot, but redirect every pkg-config
# library search to the exact runtime libraries Winlator ships.
shopt -s nullglob
# Expose all versioned ImageFs SONAMEs through linker names. This is still a
# link-only view: symlinks point back into ImageFs and no runtime files are copied.
for candidate in "$RUNTIME_LIBDIR"/*.so "$RUNTIME_LIBDIR"/*.so.*; do
    [[ -e "$candidate" ]] || continue
    name="$(basename "$candidate")"
    if [[ "$name" == *.so ]]; then
        link_name="$name"
    elif [[ "$name" =~ ^(.+\.so)\..+$ ]]; then
        link_name="${BASH_REMATCH[1]}"
    else
        continue
    fi
    if [[ ! -e "$RUNTIME_LINK_DIR/$link_name" ]]; then
        resolved="$(readlink -f "$candidate")"
        [[ -n "$resolved" ]] && ln -s "$resolved" "$RUNTIME_LINK_DIR/$link_name"
    fi
done
pc_files=("$TERMUXFS_ROOT"/lib/pkgconfig/*.pc "$TERMUXFS_ROOT"/share/pkgconfig/*.pc)
(("${#pc_files[@]}" > 0)) || fail "TermuxFS pkg-config metadata is missing"
for pc in "${pc_files[@]}"; do
    sed \
      -e "s|^prefix=.*|prefix=$TERMUXFS_ROOT|" \
      -e "s|^exec_prefix=.*|exec_prefix=\${prefix}|" \
      -e "s|^libdir=.*|libdir=$RUNTIME_LINK_DIR|" \
      -e "s|^includedir=.*|includedir=$TERMUXFS_ROOT/include|" \
      "$pc" > "$PKG_CONFIG_OVERLAY/$(basename "$pc")"
done

export PATH="$LLVM_MINGW_BIN:$TOOLCHAIN:$PATH"
export CC="$TOOLCHAIN/$TARGET-clang"
# Wine X11 OpenGL code is guarded by SONAME_LIBGL even on the EGL path.
# This link-only probe enables that code without bundling a GLX runtime.
GLX_STUB_SOURCE="${RUNNER_TEMP:-/tmp}/winlator-glx-link-stub.c"
cat > "$GLX_STUB_SOURCE" <<'EOF'
void *glXCreateContext(void) { return 0; }
EOF
"$CC" -shared -fPIC -Wl,-soname,libGL.so.1 -o "$RUNTIME_LINK_DIR/libGL.so" "$GLX_STUB_SOURCE"
readelf -d "$RUNTIME_LINK_DIR/libGL.so" | grep -q "SONAME.*libGL.so.1" || fail "GLX link-only stub has wrong SONAME"
ln -sfn libGL.so "$RUNTIME_LINK_DIR/libGL.so.1"
echo "Created link-only libGL.so.1 probe; it will not be packaged."
export CXX="$TOOLCHAIN/$TARGET-clang++"
export AS="$CC"
export AR="$TOOLCHAIN/llvm-ar"
export LD="$TOOLCHAIN/ld"
export RANLIB="$TOOLCHAIN/llvm-ranlib"
export STRIP="$TOOLCHAIN/llvm-strip"
export DLLTOOL="$LLVM_MINGW_BIN/llvm-dlltool"
export CPPFLAGS="-I$TERMUXFS_ROOT/include -I$TERMUXFS_ROOT/include/freetype2 -I$TERMUXFS_ROOT/include/SDL2"
export CFLAGS="-g0 -O2 -Wno-declaration-after-statement -Wno-implicit-function-declaration -Wno-int-conversion -DANDROID_SUPPORT_FLEXIBLE_PAGE_SIZES"
export CXXFLAGS="$CFLAGS"
export CROSSCFLAGS="-g0 -O2"
export LDFLAGS="-L$RUNTIME_LINK_DIR -Wl,-z,max-page-size=16384"
export PKG_CONFIG="/usr/bin/pkg-config"
export PKG_CONFIG_LIBDIR="$PKG_CONFIG_OVERLAY"
export PKG_CONFIG_PATH=""
export PKG_CONFIG_SYSROOT_DIR=""

# Do not let a package-config file silently pull TermuxFS runtime libraries.
for package in freetype2 fontconfig libpulse sdl2 alsa x11; do
    if pkg-config --exists "$package"; then
        flags="$(pkg-config --libs "$package")"
        case "$flags" in
            *"$TERMUXFS_ROOT/lib"*) fail "pkg-config still points at TermuxFS runtime libraries: $package: $flags" ;;
        esac
        echo "pkg-config $package: $flags"
    fi
done

export X_CFLAGS="-I$TERMUXFS_ROOT/include"
export X_LIBS="-L$RUNTIME_LINK_DIR -landroid-sysvshm"
export FREETYPE_CFLAGS="-I$TERMUXFS_ROOT/include/freetype2"
export FREETYPE_LIBS="-L$RUNTIME_LINK_DIR -lfreetype"
export FONTCONFIG_CFLAGS="-I$TERMUXFS_ROOT/include"
export FONTCONFIG_LIBS="-L$RUNTIME_LINK_DIR -lfontconfig -lfreetype"
export PULSE_CFLAGS="-I$TERMUXFS_ROOT/include"
export PULSE_LIBS="-L$RUNTIME_LINK_DIR -lpulse"
export SDL2_CFLAGS="-I$TERMUXFS_ROOT/include/SDL2"
export SDL2_LIBS="-L$RUNTIME_LINK_DIR"
export ALSA_CFLAGS="-I$TERMUXFS_ROOT/include"
export ALSA_LIBS="-L$RUNTIME_LINK_DIR -lasound"

export enable_wineandroid_drv=no

if [[ "${1:-}" != "--configure" ]]; then
    echo "Usage: $0 --configure"
    exit 2
fi

need_file "$ROOT/configure"
need_dir "$ROOT/wine-tools"

./configure \
    --enable-archs=arm64ec,aarch64,i386 \
    --host="$TARGET" \
    --prefix="$WINLATOR_INSTALL_DIR" \
    --bindir="$WINLATOR_INSTALL_DIR/bin" \
    --libdir="$WINLATOR_INSTALL_DIR/lib" \
    --exec-prefix="$WINLATOR_INSTALL_DIR" \
    --with-mingw=clang \
    --with-wine-tools="$ROOT/wine-tools" \
    --enable-win64 \
    --disable-win16 \
    --enable-nls \
    --disable-tests \
    --with-alsa \
    --without-capi \
    --without-coreaudio \
    --without-cups \
    --without-dbus \
    --without-ffmpeg \
    --with-fontconfig \
    --with-freetype \
    --without-gcrypt \
    --without-gettext \
    --with-gettextpo=no \
    --without-gphoto \
    --with-gnutls \
    --without-gssapi \
    --without-inotify \
    --without-krb5 \
    --without-netapi \
    --without-opencl \
    --with-opengl \
    --without-oss \
    --without-pcap \
    --without-pcsclite \
    --without-piper \
    --with-pthread \
    --with-pulse \
    --without-sane \
    --with-sdl \
    --without-udev \
    --without-unwind \
    --without-usb \
    --without-v4l2 \
    --without-vosk \
    --with-vulkan \
    --without-wayland \
    --without-xcomposite \
    --with-xcursor \
    --with-xfixes \
    --without-xinerama \
    --with-xinput2 \
    --with-xrandr \
    --with-xrender \
    --without-xshape \
    --with-xshm \
    --without-xxf86vm

mkdir -p "$WINLATOR_OUTPUT_DIR"
cp config.log "$WINLATOR_OUTPUT_DIR/config.log"
{
    echo "Wine source: $(git rev-parse HEAD)"
    echo "Android target: $TARGET"
    echo "Runtime ImageFs: $WINLATOR_IMAGEFS_ROOT"
    echo "Runtime library directory: $RUNTIME_LIBDIR"
    echo "Install prefix: $WINLATOR_INSTALL_DIR"
    echo
    grep -E "^(X|PULSE|SDL2|ALSA|FREETYPE|FONTCONFIG|EGL|VULKAN)_.*=" config.status 2>/dev/null || true
    echo
    grep -E "X11|PulseAudio|Pulse|SDL2|ALSA|FreeType|Fontconfig|Vulkan|EGL|GnuTLS" config.log | tail -n 100 || true
} > "$WINLATOR_OUTPUT_DIR/configure-summary.txt"

echo "Winlator Android ARM64EC configure completed."
