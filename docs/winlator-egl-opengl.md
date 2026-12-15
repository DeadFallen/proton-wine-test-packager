# Winlator EGL/OpenGL integration

## Why the build has a link-only GLX probe

The pinned Wine source has two related layers:

- `dlls/win32u/opengl.c` contains the EGL backend. It is compiled when configure detects `libEGL`, and it is activated by `WINE_USE_EGL=1`.
- `dlls/winex11.drv/opengl.c` is guarded by `SONAME_LIBGL`. When compiled, it can use the EGL function table supplied by `win32u`; its `use_egl` setting defaults to enabled. The GLX path is the fallback when the EGL function table is absent or EGL is disabled.

Winlator's Redmi 14C build defaults its native display driver to `egl`. The Winlator ImageFs provides EGL and GLES libraries but does not provide a desktop `libGL.so.1`. A normal Wine configure therefore fails at the GLX library probe even though the EGL/GLES path is available.

To retain the EGL-capable X11 OpenGL code, the Android configure step creates a tiny Bionic `libGL.so` probe in the temporary runtime-link directory. It exports only the `glXCreateContext` symbol used by the configure test and has SONAME `libGL.so.1`. This is a **link-time configure shim only**:

- It is not installed into the Wine prefix or install root.
- It is not copied into the WCP.
- It is not a GL implementation and must never be used at runtime.
- It exists only so configure defines `SONAME_LIBGL` and compiles the EGL-capable X11 OpenGL module.

## Runtime selection

The packaged `bin/wine` is a small native Android/Bionic launcher. It:

1. Preserves the caller's `argv[0]` basename when executing the real Wine loader as `wine.real`.
2. Sets `WINE_USE_EGL=1` only when the variable is unset or empty.
3. Preserves an explicit user override such as `WINE_USE_EGL=0`.

This makes Wine's EGL backend the default for the Redmi 14C Winlator component without forcing EGL when the user explicitly disables it. DXVK/VKD3D Vulkan paths are unaffected; this setting controls Wine's OpenGL path.

## Remaining device validation

The configure test proves that the EGL/GLES libraries and headers are found and that Wine's EGL code is compiled. It does **not** prove that the device EGL implementation can create the X11-backed EGL surface at runtime. That must be checked with the completed WCP on the Redmi 14C. If surface creation fails, inspect the available EGL platform extensions and the Winlator X11 native-window bridge; do not ship the link-only GLX probe as a runtime workaround.