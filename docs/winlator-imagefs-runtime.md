# Winlator 5.0 ImageFs runtime ABI inventory

Source used by the Winlator 5.0 Gradle configuration:
- Repository: `stevenmx2/winlator-imagefs-v2`
- Files: `imagefs.tar.zst.00` + `imagefs.tar.zst.01`
- Combined archive SHA256: `7838756e6a05c91afff68f4bf12aa2780f815877753f8dd354e203e99b9caf8a`
- Audit workflow: [49650551411](https://github.com/DeadFallen/proton-wine-test-packager/actions/runs/49650551411)

The archive was downloaded, checksum-verified, extracted, and inspected with ELF SONAME/NEEDED inventory. It is the runtime ImageFs used by Winlator 5.0, not a generic Termux environment.

## Relevant runtime libraries already present in ImageFs

| Subsystem | Runtime files / observed version |
|---|---|
| X11 | `libX11.so.6.4.0`, `libXext.so.6.4.0`, `libXrender.so.1.3.0`, `libXfixes.so.3.1.0`, `libXrandr.so.2.2.0` |
| Vulkan loader | `libvulkan.so.1.4.315` |
| PulseAudio | `libpulse.so`, `libpulseaudio.so`, `libpulsecommon-13.0.so`, `libpulsecore-13.0.so` |
| ALSA | `libasound.so.2.0.0`, `libasound_module_pcm_android_aserver.so` |
| SDL2 | `libSDL2-2.0.so` |
| GStreamer | 1.26.1 family, e.g. `libgstreamer-1.0.so.0.2601.0` |
| Font stack | `libfontconfig.so.1.15.0`, `libfreetype.so.6.20.2` |
| Android shared memory | `libandroid-sysvshm.so`, `libandroid-sysv-semaphore.so` |
| C++ runtime | `libc++_shared.so` |

ImageFs does **not** contain `libEGL`, `libGLES`, or `libGL.so.1`; EGL/GLES are provided by Android's system/vendor graphics stack and are resolved through the system library path. The absence of `libGL.so.1` means GStreamer GL plugins must remain disabled, consistent with Winlator's existing `WINE_GST_NO_GL=1` environment. It also has no Wayland libraries, which is not a problem for Winlator's X11 path.

The ImageFs archive contains runtime libraries and pkg-config metadata, but no development headers. The Android build still needs a matching header/sysroot source. The build should link against the exact ImageFs runtime libraries where possible, using TermuxFS/NDK headers only as a compile-time sysroot.

## Build implications

1. Winlator launches Wine with `LD_LIBRARY_PATH=<imagefs>/usr/lib:/system/lib64`. Wine component libraries are installed separately under `/opt/<component>`.
2. Do not retain the reference build's absolute Termux RPATH `/data/data/com.termux/files/usr/lib`.
3. Link against the ImageFs versions of X11, PulseAudio, ALSA, SDL2, GStreamer and Vulkan loader where possible. Do not package duplicate copies of these libraries into the Wine WCP.
4. Keep EGL/GLES linkage against Android NDK stubs; runtime resolution goes through `/system/lib64` and the device's Android graphics stack.
5. Winlator already supplies `libandroid-sysvshm.so`; do not bundle the reference project's duplicate helper without a demonstrated ABI need.
6. Keep Wine PulseAudio/ALSA as the initial audio path. Winlator already supplies its own PulseAudio server and Android ALSA plugin, so an additional AAudio driver is not required for the initial port.

This inventory is the dependency baseline for the Android Wine build. It does not claim that the Wine build is complete or that runtime validation has passed.
