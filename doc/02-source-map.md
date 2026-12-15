# 02 - Source map

Line counts are approximate (v0.70.53).

## Repository root

| File | Purpose |
|---|---|
| `Makefile` | Builds every part. `VERSION ?=` is the single version number (CI reads it). |
| `Info-Core.plist`, `Info-FB.plist`, `Info-Accel.plist`, `Info-AGDC.plist` | `Info.plist` of each kext: bundle IDs, dependencies, IOKit personalities (what each kext matches) |
| `README.md` | User guide: install, boot-args, live switches, progress |
| `ROADMAP.md`, `CONTRIBUTING.md`, `CLAUDE.md` | Plan, how to help, notes for AI assistants |
| `.github/workflows/irisxe-build.yml` | The build (started by hand, macOS 15 Intel runner) |
| `.github/workflows/irisxe-metal-research.yml` | Research job that dumps how Apple's Intel drivers talk to Metal |
| `doc/` | These pages |

## `src/` - IrisXeCore.kext (injected by OpenCore)

| File | Lines | What it does |
|---|---:|---|
| `IrisXeProbe.cpp/.hpp` | 500 | The core service on the GPU (`IrisXeProbe`): PCI, MMIO, GGTT, reads the firmware state; owns the GPU core and answers the "space ABI" calls from IrisXeAccel |
| `IrisXeGT.cpp` | 520 | First GPU engine bring-up: execlist submission without GuC, first blitter job, forcewake, engine reports |
| `IrisXeGPU.cpp` | 3400 | The permanent GPU core: engines (RCS0 render, BCS0 copy, VCS0 video), 64 KB rings, contexts (i915 gen12 context images), MSI interrupts, RC6 and clock control, per-process address spaces (PPGTT), compute dispatch, 3D draws (`mtlRunDraw3D`), hang detection and engine reset |
| `IrisXeRender.inc` | 1300 | The 3D draw template (`kDrawCmds`, 369 dwords) and fixed shaders (clear etc.) used by the draw path |
| `IrisXeCompute.inc` | 35 | Compute test kernel and state, generated with Mesa tools (`tools/shadergen`) |
| `IrisXeVideo.inc` | 420 | Video engine (VCS0) bring-up and self-test |
| `TGLRegs.h` | 40 | Register offsets |
| `IrisXeSpaceABI.h` | 130 | **The contract between IrisXeAccel and IrisXeCore**: create/destroy/map address spaces, run compute / draw / blit / video jobs. `IRISXE_SPACE_ABI` must match on both sides |
| `IrisXeDrawABI.h` | 120 | One Metal draw (`XeDrawDesc`), shared by the bundle and both kexts; IrisXeCore checks it and builds the GPU commands itself |
| `IrisXeDrawTest.h` | 20 | Draw self-test data |
| `kmod_core.c` | 12 | Kext entry points |

## `src/` - IrisXeFB.kext

| File | Lines | What it does |
|---|---:|---|
| `IrisXeFB.cpp/.hpp` | 1970 | `IrisXeFB` / `IrisXeIntelFB` (`IOFramebuffer`): takes over the firmware's mode and framebuffer, EDID and HiDPI modes, refresh rate from the real timing, display power states (display sleep, OLED doze), system sleep and restore, eDP link (re)training with the firmware's lanes/rate, DPCD reads, the GPU safety net |
| `IrisXeBacklight.cpp/.hpp` | 320 | `IODisplayParameterHandler` for the brightness slider/keys: panel PWM duty cycle, remembered across restarts |
| `IrisXeCursor.cpp` | 290 | Hardware cursor on pipe A's cursor plane (`-irisxehwcursor`) |
| `kmod_fb.c` | 12 | Kext entry points |

## `src/accel/` - IrisXeAccel.kext

| File | Lines | What it does |
|---|---:|---|
| `IrisXeAccel.cpp/.hpp` | 1090 | `IrisXeAccelerator` (`IOGraphicsAccelerator2`): start, `MetalPluginName`, registration, the GPU desktop steps 1-4, NVRAM safety marker, diagnostics (`IrisXe-Accel*`) |
| `IrisXeAccelMachines.cpp` | 1490 | Hand-written parts of our event machine (GPU progress stamps), display machine (`found_framebuffer`), command queue (parsing Metal command buffers into GPU jobs), memory mapping into process address spaces, completion thread |
| `IrisXeAccelClasses.cpp/.hpp` | 270 | **Generated** stub subclasses of Apple's accelerator classes (`tools/accelgen`), with vtable slot numbers and padding for Apple's part of each object |
| `IrisXeDisplayPipe.cpp/.hpp` | 670 | `IrisXeDisplayPipe` (`IOAccelDisplayPipe`): shows WindowServer's frames on the panel by direct scanout, CPU copy as fallback, VBL timer at the panel refresh, frame statistics (`IrisXe-DisplayPipe`) |
| `IrisXeVideo.cpp/.hpp` | 1310 | Hardware video decoding: runs the command buffers of Apple's Gen11 video driver on VCS0, resolves CodecHAL patch tokens, H.264 on by default; HEVC recording only |
| `IrisXeVtCheck.inc` | 40 | VideoToolbox checks |
| `IrisXeAccelTest.cpp` | 110 | Self-tests |
| `apple/` | - | Generated headers for Apple's accelerator base classes (no public headers exist) |
| `kmod_accel.c` | 8 | Kext entry points |

## `src/agdc/` - IrisXeAGDC.kext

| File | Lines | What it does |
|---|---:|---|
| `IrisXeAGDC.cpp/.hpp` | 450 | `IrisXeFBController` + `IrisXeAGDC` (AppleGraphicsDeviceControl): answers the attributes WindowServer asks before it draws on the GPU (vendor info `0x1`, GPU capability `0x980`, link configuration `0x921`, plane limits `0x711`) |
| `AppleGraphicsDeviceControl.h` | 40 | The Apple class layout we subclass |
| `kmod_agdc.c` | 12 | Kext entry points |

## `src/metal/` - IrisXeMTLDriver.bundle

| File | Lines | What it does |
|---|---:|---|
| `IrisXeMTLDriver.m` | 1500 | The Metal device (`IrisXeMTLDevice`, a subclass of Apple's `MTLIOAccelDevice` made at run time): which processes may use it (`allowedHere`), buffers, compute pipelines and encoders, command buffers, IOSurface handling, missing-selector catchers |
| `IrisXeMTLTexture.inc` | 1030 | Textures and samplers: formats, tiling, IOSurface textures (drawn in place or copied in/out), blits |
| `IrisXeMTLRender.inc` | 1730 | Render pipelines (vertex + fragment from our compiler) and render encoders: one `XE_KCMD_DRAW` per draw |
| `IrisXeMTLTahoe.m` | 270 | Pipeline calls that macOS 26 Tahoe uses (descriptor-based / async compute pipelines) |
| `IrisXeBuiltins.metal` | 30 | Small built-in shaders |
| `Info-MTL.plist` | 24 | Bundle plist |

## `src/compiler/` - the shader compiler (`libIrisXeCompiler.dylib`, inside the bundle)

| File | Lines | What it does |
|---|---:|---|
| `xe_compile.cpp` | 5300 | Metal AIR (LLVM bitcode) → Gen12 SIMD8 machine code, for compute kernels and vertex/fragment functions. Contains the IR clean-up passes and the instruction selector / register allocator |
| `xe_compile.h` | 100 | The two entry points (`irisxe_compile_air`, `irisxe_compile_air_render`) and `XeShaderInfo` |
| `xe_enc.h` | 290 | Gen12 instruction encoder |

LLVM is linked statically (`tools/llvm-syslibs.sh`) so the bundle needs no Homebrew libraries.

## `scripts/` - install and test

| Script | Use |
|---|---|
| `install-all.sh` (+ `install-core/fb/accel/agdc/bundle.sh`, `install-kext-common.sh`) | Installs everything; `install-core.sh` copies IrisXeCore into the mounted EFI and checks the copy |
| `irisxe-fulltest.sh` | The general test: speed, memory, GPU desktop → zip |
| `irisxe-animtest.sh`, `irisxe-fps.sh`, `irisxe-speedtest.sh`, `irisxe-profile.sh` | Smoothness and speed |
| `irisxe-videodecode.sh`, `irisxe-videotest.sh` | Hardware video decoding |
| `irisxe-wallpapertest.sh` | Live wallpapers |
| `irisxe-apptest.sh`, `irisxe-bravetest.sh`, `irisxe-pstest.sh` | App tests |
| `irisxe-lidtest.sh`, `irisxe-brighttest.sh` | Sleep/wake, brightness |
| `irisxe-airdump.sh` | Collects failing shaders (`/var/tmp/irisxe-fail/`) |
| `irisxe-hangdump.sh`, `irisxe-bootlog.sh`, `irisxe-batchtest.sh`, `irisxe-linetest.sh`, `irisxe-pipe-test.sh` | Diagnostics |
| `irisxe-linux-info.sh` | Run under Ubuntu on the same laptop: i915 register dumps, VBT, Mesa batches, `vainfo` |

## `tools/`

| Folder | Use |
|---|---|
| `xec/` | **Offline compiler tests** on Linux: `xec_test` (compute), `xec_render` (vertex/fragment), the Gen12 simulator `xesim.py`, `c_vs_sim.sh` |
| `accelgen/` | Generates `src/accel/apple` headers and `IrisXeAccelClasses` from Apple's vtable listings; `check_links.sh` checks every symbol IrisXeAccel needs exists in macOS 15 |
| `agdc/` | The same link check for IrisXeAGDC |
| `metal-research/` | The research job: dumps how Metal finds and talks to Apple's Intel drivers (vtables, ObjC classes, AIR) |
| `mps-research/` | How Metal Performance Shaders calls a driver |
| `metaltest/` | `irisxe-metaltest`: Metal tests on the real driver (`--list`, `--missing`, kernels) |
| `mtkdemo/` | A small MetalKit demo app |
| `vtdecode/` | `irisxe-vtdecode`: VideoToolbox decode test, `--compare` hardware vs software |
| `agdctest/` | AGDC client test |
| `shadergen/` | How the fixed compute/render shaders were made with Mesa tools |
| `dump-metal-driver-interface.sh` | Records the interface of Apple's Ice Lake Metal driver and kexts (names only) |
