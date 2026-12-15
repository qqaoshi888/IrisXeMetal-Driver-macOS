# 05 - Build, test and debug

## Build

- Only through GitHub Actions: **Actions → IrisXe build** (`.github/workflows/irisxe-build.yml`, macOS 15 Intel
  runner). It is started by hand by the maintainer when a version is ready; pull requests are built before merging.
- The version comes from `Makefile` (`VERSION ?=`). Also update the "(vX)" line in `README.md`.
- CI also checks: every Apple symbol IrisXeAccel / IrisXeAGDC link to exists in macOS 15 (`check_links.sh`),
  IrisXeCore links to no graphics family (OpenCore would refuse it), the bundle needs no Homebrew library.
- The artifact `IrisXe-<version>` holds the four kexts, the bundle, the install scripts and the test scripts.

## Install

1. First time: add `IrisXeCore.kext` to OpenCore `Kernel → Add`.
2. Boot-args (required): `-irisxefb -irisxegpu -irisxeaccel -irisxecompute -irisxeaccelreg -irisxemetal`, plus
   `amfi_get_out_of_my_way=0x1 amfi=0x80` for the GPU desktop.
3. `bash install-all.sh`, allow in Privacy & Security if asked, restart.
4. Keep a way back: an OpenCore entry or USB EFI without the IrisXe kexts. `-irisxeoff` makes every IrisXe kext do nothing.

All boot-args and live switches are listed in the root `README.md`.

## Where to look when something is wrong

**IORegistry properties** (`ioreg -l -w0 | grep IrisXe-`):

| Property | On | Tells |
|---|---|---|
| `IrisXe-Version` | each kext | which build is running |
| `IrisXe-GPUDesktop`, `IrisXe-GPUStep` | accelerator / FB | how far the GPU desktop got (step 1-4) |
| `IrisXe-DisplayPipe`, `IrisXe-FrameTiming` | accelerator | frames, direct scanout, flush time, timeouts |
| `IrisXe-AccelMetal`, `IrisXe-AccelMapFail` | accelerator | pages mapped / failed, draws, compute, blits |
| `IrisXe-GPU`, `IrisXe-GPUFreq` | core | engines, interrupts, RC6, clock |
| `IrisXe-Refresh`, `IrisXe-LinkConfig`, `IrisXe-LinkTrainFailed`, `IrisXe-DPCD-*` | FB | timing, eDP link, panel registers |
| `IrisXe-DozeMode`, `IrisXe-DisplayPower`, `IrisXe-EventLog`, `IrisXe-WakePanel` | FB | display sleep path and history |
| `IrisXe-Backlight` | FB | brightness handler |
| `IrisXe-AGDCResult` | FB / AGDC | AGDC state and the attributes WindowServer asked |

**Logs:**
```
log show --last 10m --predicate 'eventMessage CONTAINS "IrisXe"'
```
- Kernel lines start with `IrisXeFB:`, `IrisXeAccel:`, `IrisXeAGDC:`.
- Metal bundle lines start with `IrisXeMTL:`. Useful words to grep: `compile`, `FAILED`, `MISSING`,
  `not supported`, `placeholder`, `IOSurface`, `dispatch`.

**Failing shaders:** saved to `/var/tmp/irisxe-fail/`; `irisxe-airdump.sh` zips them. Compile them offline (doc 04).

**Compiler trace:** `sudo sysctl debug.irisxe_compiler="trace"` logs an app's render work; the words `dump` (render
targets as files) and `flipface` (test) exist too.

## Test scripts

Every test is one script that collects a zip; a tester runs one command and attaches the zip. The main ones are
`irisxe-fulltest.sh`, `irisxe-animtest.sh`, `irisxe-videodecode.sh`, `irisxe-lidtest.sh`, `irisxe-wallpapertest.sh`,
`irisxe-airdump.sh`. Under Ubuntu on the same laptop, `irisxe-linux-info.sh` captures i915 register dumps, the VBT
and Mesa batches as reference.

## Rules for changes

- One risky change per build, behind a boot-arg or sysctl until tested on hardware.
- Kernel code: no blocking in interrupt or timer paths; bounds-check everything read from user or GPU memory; a GPU
  hang may only reset the engine.
- The kexts don't link to each other; IrisXeAccel ↔ IrisXeCore only through the space ABI.
- No personal data in the repository (config.plist, serial numbers, e-mail addresses).
