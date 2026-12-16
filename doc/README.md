# IrisXe driver documentation

A macOS driver for Intel Tiger Lake Iris Xe graphics (PCI ID `8086:9a49`, Gen12 / Xe-LP) on Hackintosh laptops.
These pages explain how the driver is built, what every part of the source does, where the project stands and what
comes next. They match **v0.70.55** (15 December 2026).

| Page | What it covers |
|---|---|
| [01 - Overview](01-overview.md) | The five parts of the driver, how they talk to each other, what happens at boot |
| [02 - Source map](02-source-map.md) | Every folder and file of the repository and what it is for |
| [03 - Kernel side](03-kernel-side.md) | IrisXeCore (GPU engines, memory, power), IrisXeFB (panel), IrisXeAccel (accelerator, display pipe, video), IrisXeAGDC |
| [04 - Metal driver and shader compiler](04-metal-and-compiler.md) | The Metal bundle, which apps use it, and the compiler from Metal shaders (AIR) to Iris Xe machine code |
| [05 - Build, test and debug](05-build-test-debug.md) | GitHub Actions build, install, boot-args, diagnostics, test scripts, offline compiler tools |
| [06 - Status and what's next](06-status-and-next.md) | Where we are today, open issues, the OpenCore / USB installer plan, next steps |

Other documents in the repository root:

- `README.md` - install guide, boot-args, live switches (for users).
- `ROADMAP.md` - the longer plan (video decoding, HDMI, 60 fps).
- `CONTRIBUTING.md` - how to test and send code.
- `CLAUDE.md` - short project notes for AI coding assistants.

## Five facts to know first

1. **Apple never made a driver for this GPU.** Everything here is written from Intel's public documentation and the
   open-source Linux drivers (i915, Mesa, Intel media-driver). The repository contains no Apple code.
2. **The driver is five pieces:** three kexts in `/Library/Extensions`, one kext injected by OpenCore, and one Metal
   bundle in `/Library/GPUBundles`.
3. **Apple's graphics frameworks stay in charge.** Our kexts are subclasses of Apple's own classes
   (`IOFramebuffer`, `IOGraphicsAccelerator2`, ...), so WindowServer, Metal and VideoToolbox talk to them as if they
   were an Apple driver.
4. **We have our own shader compiler.** Metal apps hand the driver shaders in Apple's AIR format (LLVM bitcode); our
   compiler turns them into Gen12 EU instructions.
5. **Every risky change is one build, behind a boot-arg or sysctl**, tested on real hardware by the maintainer and
   testers before it becomes the default.
