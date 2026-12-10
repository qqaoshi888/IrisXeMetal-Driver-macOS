# IrisXe driver: status and plan

Last updated: 10 December 2026. Hardware: Intel Tiger Lake Iris Xe (`8086:9a49`). Tested on macOS Sequoia 15.8.1 (Xiaomi laptop, 2560×1600 60 Hz eDP panel).

## 1. Where things stand

| Version | Where | State |
|---|---|---|
| 0.70.30 | `main` before 0.70.32 | Last build tested on hardware |
| 0.70.32 | newest | QuickTime Player on the built-in GPU list, refresh rate read from the hardware, HEVC step 1 (record only, opt-in), Tahoe fixes from issue #8 (low GPU addresses, macOS 26 texture reads), these docs. **Not yet tested on hardware** |

**Works:** built-in panel at native resolution with HiDPI, brightness, sleep/wake (eDP link retrained with the firmware's own rate and lanes, any panel), Metal for WindowServer and most apps, live wallpapers, hardware H.264 decoding (identical pictures to the software decoder, safe recovery from hangs).

**Not yet:** HEVC / VP9 decoding, HDMI and USB-C displays, smooth 60 fps in heavy animations (about 30–37 fps now), every app on the GPU, testing on Tahoe.

**Will not be fixed:** Safari hardware video decoding. Safari's GPU process sandbox runs GPU drivers only from `/System/Library` (`file-map-executable` is denied for `/Library/GPUBundles`), so it can never load our Metal driver. Safari plays video fine in software. Moving the driver into the sealed system volume would fix it, but it needs more of macOS's security turned off and has to be redone after every update, so we don't do it.

## 2. Remaining work, in order

Each step is one build and one test round. One risky change per build. Every test is a script that collects a zip, so a tester only runs one command.

### 2.1 Finish 0.70.32 (easy, ready)
- Build, install, restart, then run `sudo bash irisxe-videodecode.sh v32 movie.mp4`.
- Expected: QuickTime `HARDWARE` without NVRAM `irisxe-apps`; `IrisXe-Refresh` says the registers and the EDID agree (60 Hz on the Xiaomi); a few `#hevc stream` entries in `hevc-record.txt`.
- If VideoToolbox does not offer HEVC with the live properties, step 2 moves the HEVC properties to the accelerator's start (NVRAM switch + restart).

### 2.2 HEVC decoding (medium-hard, 2–4 builds)
Apple's Ice Lake (Gen11) video driver writes the commands; Tiger Lake (Gen12) needs different sizes for the HCP commands:

| Command | Gen11 dwords | Gen12 dwords |
|---|---|---|
| HCP_PIPE_MODE_SELECT | 6 | 7 |
| HCP_SURFACE_STATE | 4 | 5 |
| HCP_PIC_STATE | 38 | 41 |
| HCP_SLICE_STATE | 11 | 13 |
| HCP_TILE_CODING | 16 | 20 |

1. 0.70.32 records real HEVC streams (done in code).
2. Translator: rewrite each HCP command from the Gen11 layout into the Gen12 one (layouts: Intel media-driver `mhw_vdbox_hcp_hwcmd_g11_X` and `_g12_X`), move the CodecHAL patch offsets that point behind a grown command, then run on VCS0 the way H.264 does.
3. Compare test: `irisxe-vtdecode --compare` decodes the same frames in software and hardware; must be identical. Then on by default.
4. HuC firmware is not needed for decoding with the long format Apple uses (checked earlier).

### 2.3 VP9 (after HEVC)
Same HCP engine on Gen12, so most of the translator is shared. Ubuntu's `vainfo` on this laptop shows VP9 profiles 0–3 and AV1 profile 0 in hardware. Only worth doing after HEVC works.

### 2.4 Refresh rates for other panels (done in 0.70.32 code, needs testers)
- The driver now reads the timing the firmware set (`TRANS_HTOTAL/VTOTAL`, `LINK_M/N` × link clock) and uses it when it differs from the EDID's first timing by more than 1 %. Checked against Ubuntu's i915 register dump on the Xiaomi: 271240 kHz, 2720×1662, 60.00 Hz.
- The display pipe's fallback timer, once-a-second work and stutter meter now use the panel's real refresh instead of a fixed 60 Hz.
- Limit: the driver still shows the mode the firmware chose; it cannot switch modes. Switching between refresh rates (for example 60/120 Hz in Settings) needs real mode setting = part of the HDMI work.
- Testers with 90/120/144/165 Hz panels: send `ioreg -l -w0 | grep IrisXe-Refresh`.

### 2.5 HDMI and USB-C displays (hard, several builds, needs a screen)
Known from the Xiaomi's VBT (Ubuntu capture): HDMI socket = **DDI B** (combo PHY B, DDC pin 2, child device type `0x60d2`); USB-C = DP-D / DP-E (Type-C ports TC1/TC2, DP alt mode, HDMI capable). Other laptops differ: read their VBT.
1. Hot-plug detection on DDI B (SDE interrupt / `SHOTPLUG_CTL_DDI`), read the EDID over GMBUS pin 2.
2. Mode setting on a free pipe/transcoder: combo PHY B in HDMI mode, DPLL for the TMDS clock, `TRANS_DDI_FUNC_CTL` HDMI mode, plane on pipe B. Values from i915 (`intel_ddi.c`, `intel_hdmi.c`, `intel_combo_phy.c`, `intel_dpll_mgr.c`).
3. A second `IOFramebuffer` for macOS, then the display pipe for it.
4. Testers need a TV or monitor. Collect register dumps with `scripts/irisxe-linux-info.sh hdmi` on Ubuntu while HDMI is plugged in; it shows exactly what i915 programs.

### 2.6 Smooth 60 fps (hard, the big redesign)
Measured: at 60 fps the big WindowServer command buffer must take under 8 ms; it takes about 12 ms (job time ~8 ms, lookups 1.3–2.3 ms, parse ~3 ms). Ubuntu's Mesa on the same laptop: 4 blurred windows at **1847 fps** (0.54 ms per frame) at ~1200 MHz, so the hardware is fast enough and the cost is our driver.

The reason (from Mesa batch dumps, `INTEL_DEBUG=bat`): Mesa sends only the state that changed, **79–101 dwords per draw**, and stalls only on a real read-after-write (render target flush + CS stall before a blur reads what was just drawn). We send the full **369-dword template** per draw.

Plan:
1. Dirty-state tracking: keep the last state sent per context; emit only packets that changed (viewport, blend, surface/sampler pointers, shaders, vertex buffers).
2. Stall only where Mesa does (render target → texture reuse).
3. Cheaper resource lookups (cache per command buffer) and a faster parser.
4. Measure with `irisxe-animtest.sh` after each step; keep each step behind a sysctl until tested.

Already tried and dropped: draw queue (pixel boxes), lean level 5 (clipped draws), fill-read blend trick (no gain).

### 2.7 More apps on the GPU
Apps run on our Metal device only when listed (built-in list, `/Library/Preferences/irisxe-apps`, or NVRAM `irisxe-apps`, read at boot). Chromium/Electron GPU processes stay on their software renderer. Each app needs a test; report app name + what breaks.

### 2.8 Robustness
- GPU recovery after hangs is weak: after a render hang some apps need a restart. Improve engine reset + context recovery.
- Tahoe (issue #8, Xiaomi TM2131, macOS 26.7.1, 0.70.30): boots, framebuffer and HiDPI work, no acceleration. Found so far:
  1. GPU memory mapping fails in the high address range ("pages mapped 0"); `-irisxelowva` fixes it. 0.70.32 uses the low range on Tahoe by itself. Real fix: find what Tahoe changed for the high range (512 MB may be too small for WindowServer on big screens).
  2. Tahoe's shaders are AIR v28: `air.read_texture_*` gets a sampler (`air.get_read_sampler()`) and a texel offset. 0.70.32's compiler handles it (checked offline: same machine code as the old form). Expect more new AIR forms; each failing shader is saved in `/var/tmp/irisxe-fail/` and can be compiled offline with `tools/xec/xec_test`.
  3. `-irisxeaccelreg` + `-irisxelowva` gave a black screen at login on Tahoe: not investigated yet.
  4. 0.70.32 on Tahoe (10 Dec): memory mapping fixed (29160 pages, 0 failed), no shader crash, but still no acceleration:
     `irisxe-metaltest --list` says "Metal knows 0", GPUWrangler shows `accel 0x0` for our GPU, display pipe frames 0.
     Cause: on Tahoe the accelerator stays `!registered, !matched` (all four boot-args set). With `-irisxeaccelreg`
     a second tester (i5-11300H, 3456×2160) got the GPU desktop at 34–42 fps, but WindowServer aborted every ~25 s:
     CoreAnimation could not get the compute pipeline `compute_average_luma` (Liquid Glass backdrop luma); our
     compiler never saw it. The software cursor was invisible (`-irisxehwcursor` fixes it).
  5. 0.70.33: Tahoe registers the accelerator by itself (`-irisxenotahoereg` turns it off); the device also answers
     the async compute-pipeline calls with reflection, and the log lists every pipeline maker of Apple's base class we
     don't replace ("IrisXeMTL: not replaced: ...") to find the one CoreAnimation uses if the abort stays.
  `IrisXeAccel` links against macOS 15's `IOAcceleratorFamily2`; Tahoe has worked so far, but keep a USB/EFI fallback.

### 2.9 OLED panels (Samsung ATNA56XG04-0, 3456×2160, issue #1)
- Works: boot, native resolution + HiDPI, the firmware's link recognised (rate-select index 2 = 5.4 Gbps, 4 lanes).
- Brightness: OLED panels have no PWM backlight; brightness goes over the eDP AUX channel (DPCD 0x700 caps, 0x720
  backlight mode / enable, 0x722–0x723 brightness; i915 `intel_dp_aux_backlight.c`). Not supported yet ("IrisXe-Backlight
  not available", slider greyed out).
- Display sleep: after idle display sleep the OLED stayed black (system responsive, reboot needed). The log of that
  moment has no IrisXeFB lines: display sleep was not logged. On display sleep the driver turns the PWM backlight off
  and puts the panel in D3 (DPCD 0x600); on wake D0 + link retrain + backlight. 0.70.33 logs each step. Test:
  `-irisxenostageb` (panel stays in D0) tells whether D3/retrain is the cause. Workaround: `sudo pmset -a displaysleep 0`.

## 3. Testing rules (for everyone)
- Builds: GitHub Actions → **IrisXe build**, started by hand by the maintainer when a version is ready (version from `Makefile`).
- Install: `bash install-all.sh`, allow in Privacy & Security, restart.
- Every test is a script in the package that writes a zip; attach the zip to the issue.
- Keep an OpenCore entry without the IrisXe kexts (or a USB EFI) to roll back.
- Boot-args are in the README; `-irisxenovideo` turns video decoding off.
