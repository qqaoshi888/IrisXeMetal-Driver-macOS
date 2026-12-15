# 01 - Overview

## The five parts

| Part | Built from | Installed to | Job |
|---|---|---|---|
| `IrisXeCore.kext` | `src/IrisXeProbe.cpp`, `IrisXeGT.cpp`, `IrisXeGPU.cpp`, `IrisXeRender.inc`, `IrisXeCompute.inc`, `IrisXeVideo.inc` | OpenCore `EFI/OC/Kexts` | Starts the GPU: MMIO, GGTT, engines (render RCS0, copy BCS0, video VCS0), interrupts, power saving (RC6, clocks), per-process GPU address spaces, GPU jobs |
| `IrisXeFB.kext` | `src/IrisXeFB.cpp`, `IrisXeBacklight.cpp`, `IrisXeCursor.cpp` | `/Library/Extensions` | The built-in panel: takes over the firmware's mode, EDID, HiDPI modes, brightness, hardware cursor, display and system sleep (eDP link retraining) |
| `IrisXeAccel.kext` | `src/accel/*` | `/Library/Extensions` | Apple's accelerator family (`IOAcceleratorFamily2`) for our GPU: GPU memory, command buffers, contexts, the display pipe (the GPU-drawn desktop), hardware video decoding |
| `IrisXeAGDC.kext` | `src/agdc/*` | `/Library/Extensions` | A stand-in for AppleGraphicsDeviceControl, which WindowServer needs before it draws the desktop on the GPU |
| `IrisXeMTLDriver.bundle` | `src/metal/*`, `src/compiler/*` | `/Library/GPUBundles` | The user-space Metal driver loaded into apps and WindowServer, with our shader compiler (`libIrisXeCompiler.dylib`) |

## Why IrisXeCore is loaded by OpenCore

macOS 11+ loads kexts in three kernel collections: **Boot KC** (kernel + basics), **System KC** (Apple's other
kexts, including `IOGraphicsFamily` and `IOAcceleratorFamily2`) and **Aux KC** (third-party kexts from
`/Library/Extensions`, built by `kmutil`).

- `IrisXeCore` only needs the kernel and `IOPCIFamily`, so OpenCore can inject it into the Boot KC. It starts the GPU
  early and does not depend on any graphics family.
- `IrisXeFB`, `IrisXeAccel` and `IrisXeAGDC` are subclasses of System KC classes, so they must live in the Aux KC.
- The kexts never link to each other. `IrisXeAccel` asks `IrisXeCore` for work with
  `IOService::callPlatformFunction("IrisXeSpace", ...)` (the "space ABI", `src/IrisXeSpaceABI.h`), so either side can be
  updated alone as long as `IRISXE_SPACE_ABI` matches.

## How a frame reaches the screen

```mermaid
flowchart TD
    A[App / WindowServer] -->|Metal calls| B[IrisXeMTLDriver.bundle]
    B -->|shader AIR| C[our compiler: AIR -> Gen12 code]
    B -->|command buffers via IOKit user client| D[IrisXeAccel.kext]
    D -->|space ABI: map memory, run draw / compute / blit jobs| E[IrisXeCore.kext]
    E -->|ring buffers, contexts| G[(Iris Xe GPU)]
    D -->|display pipe: finished frame| F[IrisXeFB.kext]
    F -->|plane registers / scanout| P[Panel]
```

1. WindowServer (or an app) calls Metal. Metal loads our bundle because the accelerator's `MetalPluginName` points to it.
2. The bundle creates textures and buffers (GPU memory mapped into the process's own GPU address space), compiles
   shaders with our compiler, and records draws, compute dispatches and blits.
3. On commit, the bundle sends a command buffer to `IrisXeAccel` through Apple's `IOAccelCommandQueue` user client.
4. `IrisXeAccel` parses it and asks `IrisXeCore` to run each job on the render, copy or video engine.
5. WindowServer presents frames through the **display pipe** (`IrisXeDisplayPipe`): the finished frame is shown
   directly by pointing the panel's plane at it ("direct scanout"), or copied with the CPU as a fallback.

## Boot sequence (normal internal-disk boot)

1. OpenCore injects `IrisXeCore` → `IrisXeProbe` matches the GPU, maps MMIO, reads the firmware's state, and with
   `-irisxegpu` sets up the GPU engines, interrupts and RC6.
2. The System KC brings `IOGraphicsFamily`; the Aux KC brings our kexts. `IrisXeIntelFB` (score 30001) wins the
   framebuffer slot on the GPU over Apple's basic boot display (`IONDRVFramebuffer`) and takes over the firmware's mode.
3. `IrisXeAccelerator` starts on the GPU and is published (`registerService`, default since v0.70.51).
4. GPU desktop steps:
   - step 1: the accelerator runs;
   - step 2: Metal knows our GPU;
   - step 3: `IrisXeAGDC` publishes the AGDC that WindowServer asks for;
   - step 4: the display pipe is handed to Apple's display machine, and WindowServer draws the desktop on the GPU.
   `IrisXe-GPUDesktop` shows how far it got.
5. **Safety net:** if a boot did not reach step 4, the next boot is CPU-drawn once (NVRAM `irisxe-gpuboot`), so a bad
   build can't lock you out.

## Where the knowledge comes from

| Topic | Source |
|---|---|
| Registers, engine setup, context images, RC6 | Intel PRMs for Gen12, Linux i915 (`gt/`, `display/`) |
| eDP link training, AUX, backlight | i915 `intel_dp*.c`, `intel_dp_aux_backlight.c`, the panel's DPCD |
| 3D state, draw packets | Mesa (iris / anv) and batch dumps captured with `INTEL_DEBUG=bat` on the same laptop |
| Instruction encoding | Mesa's `brw` encoder and the Gen12 ISA docs (`src/compiler/xe_enc.h`) |
| Video commands | Intel media-driver (`mhw_vdbox_*`) |
| Apple interfaces | Class and method names, vtable layouts and observed behaviour (clean-room, `tools/accelgen`, `tools/metal-research`) |
