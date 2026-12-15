# 06 - Status and what's next

State on 15 December 2026, **v0.70.53**.

## Test machines

| Machine | Panel | macOS | Who |
|---|---|---|---|
| Xiaomi laptop (maintainer) | 2560×1600 60 Hz LCD | Sequoia 15.8.1 | zep245 |
| Xiaomi TM2131 | Samsung ATNA56XG04-0, 3456×2160 OLED | Tahoe 26.7.1 | MaxGivno |
| Xiaomi TM2029 / RedmiBook | Samsung ATNA56XG04-0 OLED | Tahoe 26.7.3 | htom78 |

## What works

- Built-in panel at native resolution with HiDPI; refresh rate from the real timing; eDP link with the firmware's
  lanes and rate (4 × 5.4 Gbps on the OLED panels).
- Brightness on PWM panels, display sleep, system sleep and wake.
- **OLED display sleep** (v0.70.52, issue #1): confirmed on two OLED laptops (wake after 32 s and after 1.8 s).
- The whole desktop drawn on the GPU from boot (step 4), on Sequoia and Tahoe, with direct scanout.
- Metal compute and rendering with our own compiler; Tahoe's Liquid Glass shaders, Core Image, WhatsApp, live
  wallpapers; hardware H.264 decoding.

## Open problems

| Area | State | Issue |
|---|---|---|
| Photos viewer blank | Core Image renders the full image into a 2-plane (YUV) IOSurface we hold as a copy; the copy-out may never happen. v0.70.53 copies out when the **kernel** writes the texture and logs every copy per plane | #9 |
| MPS / Core Image shaders | v0.70.53 remaps buffer 30 and sampler 8; still missing: out-of-registers kernel, `gather_texture_2d`, BC7 (format 152) | #8 |
| Notes crash | MPSImage assertion after GPU buffer allocations fail | #8 |
| OLED brightness | No PWM on OLED; i915 uses DPCD 0x344 / 0x354-0x355 on this panel. Not implemented | #1 |
| OLED system sleep / lid close | Untested | #1 |
| Smooth 60 fps | Heavy animations reach ~30-37 fps; we send the full 369-dword draw template, Mesa sends 80-100 dwords | ROADMAP 2.6 |
| HEVC / VP9 | Recording only; needs a Gen11 → Gen12 HCP command translator | ROADMAP 2.2-2.3 |
| HDMI / USB-C | Not started (needs mode setting) | ROADMAP 2.5 |
| Dock stutter on heavy Safari pages | Probably Safari's own CPU rendering; not confirmed | - |

## The OpenCore / USB installer plan (experimental)

**Goal:** the macOS installer runs with GPU acceleration, using this driver, with everything loaded from a USB stick
through OpenCore (the installer has no `/Library/Extensions`).

**Problem:** OpenCore can only inject kexts into the Boot KC, but `IrisXeFB` / `IrisXeAccel` / `IrisXeAGDC` are
subclasses of System KC classes, which load later.

**Design (private `testing` repository, versions 0.72.x / 0.73.x):**
- `IrisXeCore` carries copies of all three kexts, built against local **stand-in classes** ("shims") instead of
  Apple's (`IrisXeFBShim` for `IOFramebuffer`, 19 accelerator shims, an AGDC shim).
- An **IrisXe Linker** inside IrisXeCore waits for Apple's families to load, resolves every Apple symbol the copies
  use, fills import stubs and vtable slots, and re-parents each shim class to Apple's real class.
- The Metal bundle is loaded from the stick (`irisxe-metalpath=/Volumes/<stick>`).
- On a stick boot the disk kexts step aside (GPU property `irisxe-corefb`; in `main` since v0.70.51).

**Where it stands:**

| Version | Result |
|---|---|
| 0.72.8 | All four families link ("LINKED: all moved parts can start"), but our display driver never started; Apple's boot display took the GPU |
| 0.72.9-0.72.11 | Starting the display driver by hand froze the whole machine (two display drivers on one screen) |
| 0.72.12-0.72.13 | `irisxe-corestop=N` found that make / init / attach / probe work; fixed the safety net blocking every second boot |
| 0.73.0 | Symbols read **from memory** (macOS 11+ keeps `__LINKEDIT` of every KC kext), no disk, no waiting: works |
| 0.73.1 | Our display driver joins IOKit's own matching (personality back, links inside `probe`, safe `free`) to win the GPU before Apple's boot display. **Not tested yet** |

**Next for the plan:** test 0.73.1. If our driver wins the GPU, start the accelerator, then the Metal bundle from the
stick, then try the Tahoe installer. If it doesn't win, the fallback idea is to keep Apple's boot display in the
installer (OpenCore `Resolution = Max` for a sharp screen) and run only our accelerator on top of it.

## Next steps (main driver)

1. **#9 Photos:** read the v0.70.53 log of one viewer opening; fix the copy-out path it points to.
2. **#8:** out-of-registers kernel (better spilling), `gather_texture_2d`, BC7 decode; then the Notes buffer allocation
   failures (GPU address space use with big MPS images).
3. **#1:** OLED brightness over DPCD (0x344 / 0x354-0x355 as i915 uses on this panel); test OLED system sleep.
4. **Speed:** dirty-state tracking for draws (send only changed state, stall only where Mesa does).
5. **Video:** HEVC translator, then VP9.
6. **Displays:** HDMI on DDI B, then USB-C.
