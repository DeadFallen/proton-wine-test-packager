#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

INSTALL="$TMP/install"
UPSTREAM="$TMP/upstream/files"
OUT="$TMP/output"

mkdir -p \
  "$INSTALL/bin" \
  "$INSTALL/lib/wine/aarch64-unix" \
  "$INSTALL/lib/wine/aarch64-windows" \
  "$INSTALL/lib/wine/i386-windows" \
  "$INSTALL/share/wine" \
  "$UPSTREAM/share/wine/mono" \
  "$UPSTREAM/share/default_pfx_arm64/drive_c/windows/system32" \
  "$UPSTREAM/share/default_pfx_arm64/drive_c/windows/syswow64" \
  "$UPSTREAM/share/default_pfx_arm64/dosdevices" \
  "$UPSTREAM/share/fonts" \
  "$UPSTREAM/share/soundfonts" \
  "$UPSTREAM/share/openxr"

printf 'android-wine-placeholder\n' > "$INSTALL/bin/wine"
printf 'android-wineserver-placeholder\n' > "$INSTALL/bin/wineserver"
printf 'android-ntdll-placeholder\n' > "$INSTALL/lib/wine/aarch64-unix/ntdll.so"
printf 'android-winedmo-placeholder\n' > "$INSTALL/lib/wine/aarch64-unix/winedmo.so"
printf 'arm64ec-ntdll-placeholder\n' > "$INSTALL/lib/wine/aarch64-windows/ntdll.dll"
printf 'arm64ec-winedmo-placeholder\n' > "$INSTALL/lib/wine/aarch64-windows/winedmo.dll"
printf 'i386-ntdll-placeholder\n' > "$INSTALL/lib/wine/i386-windows/ntdll.dll"
printf 'wine-data\n' > "$INSTALL/share/wine/wine.inf"
printf 'mono-data\n' > "$UPSTREAM/share/wine/mono/mono.txt"
printf 'font-data\n' > "$UPSTREAM/share/fonts/font.txt"
printf 'soundfont-data\n' > "$UPSTREAM/share/soundfonts/soundfont.sf2"
printf 'openxr-json\n' > "$UPSTREAM/share/openxr/runtime.json"
printf 'system-registry\n' > "$UPSTREAM/share/default_pfx_arm64/system.reg"
printf 'user-registry\n' > "$UPSTREAM/share/default_pfx_arm64/user.reg"
printf 'prefix-builtin-link\n' > "$INSTALL/lib/wine/aarch64-windows/ntdll.dll"
ln -s ../../../../../lib/wine/aarch64-windows/ntdll.dll \
  "$UPSTREAM/share/default_pfx_arm64/drive_c/windows/system32/ntdll.dll"
ln -s ../../../../../lib/wine/i386-windows/ntdll.dll \
  "$UPSTREAM/share/default_pfx_arm64/drive_c/windows/syswow64/ntdll.dll"
ln -s ../drive_c "$UPSTREAM/share/default_pfx_arm64/dosdevices/c:"
ln -s / "$UPSTREAM/share/default_pfx_arm64/dosdevices/z:"

bash -n "$ROOT/scripts/package-winlator-android-wcp.sh"
SKIP_ELF_CHECK=1 SKIP_LAUNCHER_BUILD=1 bash "$ROOT/scripts/package-winlator-android-wcp.sh" "$INSTALL" "$UPSTREAM" "$OUT"

PACKAGE="$OUT/proton-11-14.8-arm64ec-android.wcp"
test -s "$PACKAGE"
tar -xJOf "$PACKAGE" ./bin-arm64/wine | grep -F "WINE_USE_EGL=1" >/dev/null
tar -tJf "$PACKAGE" | grep -F "./bin-arm64/wine.real" >/dev/null
tar -tJf "$PACKAGE" | grep -Eq '^\./profile\.json$'
tar -tJf "$PACKAGE" | grep -Eq '^\./prefixPack\.txz$'
tar -tvJf "$PACKAGE" | grep -F "bin -> bin-arm64" >/dev/null
tar -xJOf "$PACKAGE" ./profile.json | python3 -c '
import json,sys
p=json.load(sys.stdin)
assert p["type"] == "Proton"
assert p["versionName"] == "11-14.8-arm64ec"
assert p["wine"]["binPath"] == "bin"
assert p["wine"]["libPath"] == "lib"
assert p["wine"]["prefixPack"] == "prefixPack.txz"
'
tar -xJOf "$PACKAGE" ./prefixPack.txz | tar -tJf - | grep -Eq '^\.wine/system\.reg$'
tar -xJOf "$PACKAGE" ./prefixPack.txz | tar -tJf - | grep -Eq '^\.wine/user\.reg$'
PREFIX_LIST="$(tar -xJOf "$PACKAGE" ./prefixPack.txz | tar -tJf -)"
if grep -F "system32/ntdll.dll" <<<"$PREFIX_LIST" >/dev/null; then echo "builtins symlink leaked into prefixPack" >&2; exit 1; fi
test -s "$PACKAGE.sha256"
echo "Android WCP packaging self-test passed."
