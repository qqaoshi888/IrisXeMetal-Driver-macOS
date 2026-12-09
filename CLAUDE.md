# Notes for Claude Code (and other AI assistants)

macOS driver for Intel Tiger Lake Iris Xe (`8086:9a49`, Gen12 / Xe-LP) on Hackintosh laptops, built from Intel's public docs and Linux i915 / Mesa / media-driver. Target: macOS Sequoia 15 (Intel), must stay Tahoe-compatible. Status and plan: `ROADMAP.md`.

## Layout
- `src/IrisXeProbe.cpp`, `IrisXeGT.cpp` (IrisXeCore.kext) – PCI, MMIO, GGTT, engines (render RCS0, video VCS0), resets. `TGLRegs.h` – register offsets.
- `src/IrisXeFB.cpp` – IOFramebuffer for the eDP panel: inherits the firmware's mode, backlight, eDP link (re)training after sleep.
- `src/accel/` – IOAcceleratorFamily2 subclasses (IrisXeAccel): contexts, command buffers, display pipe, video (`IrisXeVideo.cpp`: Apple's Gen11 VA driver commands run on VCS0, CodecHAL patch tokens resolved here).
- `src/IrisXeGPU.cpp` – 3D draw path: per-draw template `kDrawCmds` (369 dwords), state slots, lean levels.
- `src/metal/` – the Metal driver bundle (`IrisXeMTLDriver.m`, app allow-list); `src/compiler/` – its shader compiler (LLVM AIR → Gen12 EU). `src/agdc/` – AppleGraphicsDeviceControl stand-in.
- `tools/` – test programs (`irisxe-vtdecode`, metal tests) and link checks. `scripts/` – install and test scripts.

## Rules
- Build only through GitHub Actions (`.github/workflows/irisxe-build.yml`, macos-15-intel). There is no local build in Linux containers.
- One risky change per build; new behaviour behind a boot-arg or sysctl until tested on hardware.
- Version: `Makefile` `VERSION ?=` and the README "(vX)" lines only (CI reads it from the Makefile).
- Tests are scripts that collect everything into a zip in one run; testers should not have to type many commands.
- Do not add personal data (config.plist, serials, e-mail addresses) to the repo.
- Kernel code: no blocking in interrupt/timer paths, bounds-check everything read from user/GPU memory, a GPU hang must only reset the engine.

## Useful facts
- Live switches: `sysctl debug.irisxe_*` (README lists them). Diagnostics are IORegistry properties named `IrisXe-*` on the accelerator / framebuffer.
- Reference data captured with Ubuntu on the test laptop: Mesa draw batches (~80–100 dwords/draw), i915 register dumps, VBT (HDMI on DDI B), `vainfo`.
- VideoToolbox lists a hardware decoder only if a Metal device of the client process carries the decoder's registry key; our Metal device is hidden except in allow-listed apps.
