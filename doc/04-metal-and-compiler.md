# 04 - Metal driver and shader compiler

## How Metal finds our driver

1. `IrisXeAccelerator` publishes `MetalPluginName` (and the bundle path) on the GPU.
2. When a process uses Metal, Metal loads `/Library/GPUBundles/IrisXeMTLDriver.bundle`.
3. The bundle's constructor (`xe_register`) decides whether this process may use the GPU (`allowedHere`). If yes, it
   creates the class `IrisXeMTLDevice` at run time as a subclass of Apple's `MTLIOAccelDevice` and adds our methods.
   If no, the device stays hidden and the process uses the CPU (Apple's software renderer).

**Who may use it** (`allowedHere`, in this order):
- our test programs (`irisxe-metaltest`, `irisxe-mtkdemo`) or `IRISXE_MTL=1`;
- every process when this boot has the GPU desktop (`IrisXeIntelFB` present);
- not when listed in NVRAM `irisxe-noapps`;
- when listed in the built-in list, `/Library/Preferences/irisxe-apps` or NVRAM `irisxe-apps`;
- the video test boot;
- everything with `-irisxemtlall`.

**WindowServer and AMFI.** WindowServer is an Apple platform binary and only maps Apple-signed libraries, so the
GPU desktop needs `amfi_get_out_of_my_way=0x1 amfi=0x80`.

## What the bundle implements

| Area | File | Notes |
|---|---|---|
| Device, buffers, heaps | `IrisXeMTLDriver.m` | GPU memory through Apple's `MTLIOAccel*` base classes; each process has its own GPU address space |
| Compute | `IrisXeMTLDriver.m` | Pipelines from `irisxe_compile_air`; encoders keep buffers (0-30), textures (0-127), samplers (0-15); a dispatch becomes one `XE_KCMD_DISPATCH` |
| Render | `IrisXeMTLRender.inc` | Pipelines from `irisxe_compile_air_render` (vertex + fragment); a draw becomes one `XE_KCMD_DRAW` with a full `XeDrawDesc` |
| Textures | `IrisXeMTLTexture.inc` | Formats, tiling, mipmaps, samplers, blits |
| IOSurfaces | `IrisXeMTLTexture.inc` | Drawn in place when the layout allows, otherwise a **copy**: copied in before GPU use, copied out when the command buffer completes if the GPU wrote it (`markIOS`) |
| Tahoe | `IrisXeMTLTahoe.m` | Descriptor-based / async / precompiled compute pipeline calls of macOS 26 |
| Safety | `IrisXeMTLDriver.m` | Missing-selector catchers: an unknown method logs `MISSING -[class sel]` and returns 0 instead of crashing |

**Slot remaps** (v0.70.52/53): the GPU sees compute buffers 0-5, textures 0-7, samplers 0-7. A kernel that uses a
higher Metal index gets a free slot from the compiler, which writes `texmap 64>7`, `bufmap 30>5`, `sampmap 8>0` in its
log. The bundle reads that and binds the app's object to the chosen slot at dispatch.

## The compiler (`src/compiler/xe_compile.cpp`)

Input: AIR, Apple's Metal intermediate form (LLVM bitcode from `-[MTLFunction bitcodeData]`), read with the LLVM-C API.
Output: Gen12 EU machine code, SIMD8.

**Two entry points** (`xe_compile.h`):
- `irisxe_compile_air` - compute kernels. Returns code, info bits (threadgroup memory, barriers, private bytes,
  constexpr samplers, threadgroup argument) and a log line.
- `irisxe_compile_air_render` - vertex and fragment functions. Returns `XeShaderInfo`: register layout, push
  constants, vertex inputs, varyings, render targets, flags (discard, depth, ...), constexpr samplers, buffer slots.

**Steps of one compile:**
1. Read the bitcode, find the function and its argument metadata (`air.buffer`, `air.texture`, `air.sampler`,
   built-ins like `air.thread_position_in_grid`).
2. Clean-up passes on the LLVM IR, for example: inline helpers, `splitStructPhis`, `constGlobalLoads` (constant arrays),
   `splitAggMemOps` (whole array/struct loads and stores, v0.70.52), `simplifyAllocas`, `foldConstants`,
   `unrollShortLoops`, `splitSincos`, `hoistConstLoads`, `groupReads`, `sinkSamples`, `sinkAcrossBlocks`.
3. Bind arguments to registers and slots (the remaps above).
4. Select Gen12 instructions for every IR instruction: math, memory (buffers by address, textures by sampler
   messages), barriers, atomics, `air.*` intrinsics.
5. Register allocation (registers g15..g119 for compute); when there are too many live values, spill to scratch or
   fail with "kernel too big".
6. Encode with `xe_enc.h`.

**Known limits today:** 64-bit memory accesses in some forms, `air.gather_texture_*`, BC7 textures (format 152),
very large kernels running out of registers, threadgroup buffers other than index 0. Every failing shader is saved to
`/var/tmp/irisxe-fail/` and can be compiled offline.

## Offline compiler work (Linux)

```
g++ -std=c++17 -O1 -I$(llvm-config --includedir) src/compiler/xe_compile.cpp tools/xec/xec_test.cpp \
    $(llvm-config --ldflags) -lLLVM-18 -o xect
./xect shader.bc functionName out.bin
```

`tools/xec/xec_render.cpp` does the same for vertex/fragment. `tools/xec/xesim.py` runs compute code in a Gen12
simulator to check the result. Before a compiler change ships, recompile a corpus of real shaders and check that the
output of everything that worked before is unchanged.
