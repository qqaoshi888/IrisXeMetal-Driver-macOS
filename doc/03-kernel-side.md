# 03 - Kernel side

## IrisXeCore.kext - the GPU itself

The service is `IrisXeProbe` (matches `8086:9a49`, its own `IOMatchCategory`, so it runs next to any display driver).
`-irisxegt` wakes the GPU briefly and reports the engines; `-irisxegpu` starts the permanent GPU core
(`IrisXeGPU.cpp`).

**What the GPU core sets up**

| Piece | How |
|---|---|
| MMIO and GGTT | BAR0 mapped; our pages (rings, contexts, status pages, cursor) mapped into the global GTT |
| Engines | RCS0 (render + compute), BCS0 (copy/blit), VCS0 (video). Execlist submission **without GuC firmware**, like i915 on Tiger Lake. Context images follow i915 `gen12_rcs_offsets` / `gen12_xcs_offsets` |
| Rings | 64 KB per engine; a job uses at most half |
| Interrupts | MSI; every job ends with `MI_USER_INTERRUPT`; a 50 ms poll is only a fallback |
| Power | RC6 (i915 `gen11_rc6_enable`, no GuC), forcewake held only while a job runs, clock control ("boost"), all redone after system sleep |
| Address spaces | One PPGTT per Metal process: GPU VA 0-512 MB in every space, plus 1-4 GB in process spaces (`IRISXE_LO_END`, `IRISXE_HI_VA`, `IRISXE_HI_END` in `IrisXeSpaceABI.h`). `-irisxelowva` limits programs to the low 512 MB |
| Jobs | Compute dispatch, 3D draws (`mtlRunDraw3D`, built from the `kDrawCmds` template after checking every field of `XeDrawDesc`), blits, video runs |
| Recovery | Hang detection and engine reset; a hang must only reset that engine (`-irisxenoreset` turns it off) |

**The space ABI** (`src/IrisXeSpaceABI.h`). IrisXeAccel calls
`callPlatformFunction("IrisXeSpace", false, op, &args, ...)` on `IrisXeProbe`. Operations: create / destroy a space,
map / unmap pages, run compute, run a draw (or an array of draws in one job), wait for a sequence number, video run /
self-test. The version `IRISXE_SPACE_ABI` (12 today) is checked at start; a mismatch means "install both from the same
build".

## IrisXeFB.kext - the panel

Classes: `IrisXeFB` (score 30000) and `IrisXeIntelFB` (30001, the default name), both `IOFramebuffer`, in the
`IOFramebuffer` match category. Winning that category keeps Apple's basic boot display (`IONDRVFramebuffer`) off the GPU.

| Area | What it does |
|---|---|
| Mode | Takes over the mode and framebuffer the firmware set (no mode setting yet); reads the plane registers for the console info |
| EDID | Read over AUX/DDC; gives the native mode plus HiDPI modes |
| Refresh rate | From the real timing registers (`TRANS_HTOTAL/VTOTAL`, `LINK_M/N` × link clock), compared with the EDID (`IrisXe-Refresh`) |
| Brightness | `IrisXeBacklight`: PWM duty cycle, saved and restored across restarts. OLED panels have no PWM: brightness over DPCD AUX is not done yet |
| Display sleep | LCD: backlight off, panel D3 (DPCD 0x600), on wake D0 + link retrain + backlight. **OLED doze** (v0.70.52, Samsung ATNA56XG04-0 or any panel without PWM): panel, link and `PP_CONTROL` left untouched (`IrisXe-DozeMode`) |
| System sleep | Saves the display registers, rebuilds the display after wake if the pipe is off |
| eDP link | Retrains with the lanes and rate the firmware chose (`IrisXe-LinkConfig`), including rate-select panels (DPCD 0x115); careful retries with the panel's own training interval |
| Cursor | `IrisXeCursor`: hardware cursor plane (`-irisxehwcursor`) |
| Safety net | NVRAM `irisxe-gpuboot`: after a boot that didn't reach the GPU desktop, the next one is CPU-drawn once |

## IrisXeAccel.kext - accelerator, display pipe, video

Apple ships no headers for `IOAcceleratorFamily2`. `tools/accelgen` generates them from vtable listings of macOS 15,
and the stub subclasses in `IrisXeAccelClasses.cpp` (with each override's vtable slot). `tools/accelgen/check_links.sh`
checks in CI that every Apple symbol we use exists.

| Class | Apple parent | Role |
|---|---|---|
| `IrisXeAccelerator` | `IOGraphicsAccelerator2` | The accelerator on the GPU: `MetalPluginName` = our bundle, registration, GPU desktop steps |
| `IrisXeEventMachine` | `IOAccelEventMachineFast2` | GPU progress stamps and barriers |
| `IrisXeDisplayMachine` | `IOAccelDisplayMachine` | Finds the framebuffer (`found_framebuffer`) and makes the display pipe |
| `IrisXeDisplayPipe` | `IOAccelDisplayPipe` | Puts WindowServer's frames on the panel |
| `IrisXeGLContext`, `IrisXe2DContext`, video context | `IOAccelGLContext2`, `IOAccel2DContext2`, ... | Contexts; 2D blits |
| command queue, resources, memory maps, device | `IOAccelCommandQueue`, `IOAccelResource2`, ... | Command buffer parsing (`processCommandBuffer`, segments, kernel commands), GPU memory |

**Command buffers.** The bundle writes kernel commands (`XE_KCMD_DISPATCH`, `XE_KCMD_DRAW`, blits) into Apple's
command buffer segments. IrisXeAccel parses them, maps each resource's pages into the process's GPU space through
IrisXeCore, and runs the jobs. A completion thread signals Metal when they finish.

**GPU desktop steps** (`IrisXe-GPUDesktop`, `IrisXe-GPUStep`): 1 accelerator running, 2 Metal sees the GPU,
3 IrisXeAGDC publishes the AGDC, 4 the display pipe is handed to Apple's display machine and WindowServer draws on
the GPU. The accelerator is published by default since v0.70.51 (`-irisxenoaccelreg` turns it off).

**Display pipe** (`IrisXe-DisplayPipe`): direct scanout (the panel's plane points at WindowServer's frame), CPU copy as
fallback (`-irisxecopy`, sysctl `debug.irisxe_scanout=0`), VBL timer at the panel refresh, counters for frames,
skipped frames, flush time and timeouts.

**Video** (`IrisXeVideo.cpp`): Apple's Ice Lake (Gen11) video driver writes the command buffers; we run them on VCS0
of the Gen12 GPU and resolve the CodecHAL patch tokens. H.264 works and is on by default (`-irisxenovideo` turns it off).
HEVC is only recorded (`debug.irisxe_hevc=1`): Gen12 HCP commands are longer than Gen11's, so a translator is needed
(ROADMAP 2.2). Safari can't use it: its GPU process sandbox only loads drivers from `/System/Library`.

## IrisXeAGDC.kext

WindowServer only draws the desktop on a GPU after it finds an AppleGraphicsDeviceControl service for it. IrisXeAGDC
makes `IrisXeFBController` under the GPU and publishes `IrisXeAGDC` there. It answers the attributes Apple's own
Intel framebuffer answers (from research round 16): vendor info `0x1`, GPU capability `0x980`, link configuration
`0x921` (IOPresentment reads the screen timing from it), plane limits `0x711`. Others return "unsupported".
It starts in "off" mode and is switched on by the accelerator at step 3 (`IrisXe-AGDCResult`).
