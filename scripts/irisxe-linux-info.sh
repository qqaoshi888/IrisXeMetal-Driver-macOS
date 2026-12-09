#!/bin/bash
# IrisXe research helper for Ubuntu: records how Linux's own Intel driver (i915) sets up this laptop's GPU, so the
# macOS driver can copy the working values (display ports, HDMI, refresh rates, video decoding).
#   sudo bash irisxe-linux-info.sh            normal run (HDMI cable unplugged)
#   sudo bash irisxe-linux-info.sh hdmi       run again with an HDMI screen plugged in and showing the desktop
#   bash irisxe-linux-info.sh draw            smoothness research (see below)
# Writes irisxe-linux-<label>-HHMMSS.zip in this folder. Reads only - changes nothing.
cd "$(dirname "$0")" || exit 1
# bash irisxe-linux-info.sh draw     (WITHOUT sudo - it asks for the password itself)
#   Smoothness research: how Linux's own GPU driver (Mesa) draws. Runs a desktop-like test (windows with blur and
#   shadows) for about 1 minute: frames per second, GPU busy and clock speed, and the exact GPU commands Mesa sends
#   per drawing (to copy its lean way of drawing into the macOS driver). Windows open and close by themselves.
if [ "$1" = draw ]; then
    if [ "$(id -u)" = 0 ]; then echo "Run this one WITHOUT sudo: bash irisxe-linux-info.sh draw"; exit 1; fi
    OUT="irisxe-linux-draw-$(date +%H%M%S)"
    mkdir -p "$OUT"
    sudo -v || exit 1
    if [ "$XDG_SESSION_TYPE" = wayland ]; then GL="glmark2-es2-wayland glmark2-wayland"; else GL="glmark2-es2-x11 glmark2-x11 glmark2-es2 glmark2"; fi
    G=""
    for g in $GL; do command -v "$g" >/dev/null && { G=$g; break; }; done
    if [ -z "$G" ]; then
        echo "Installing the test program..."
        for g in $GL; do sudo apt-get install -y "$g" >> "$OUT/apt.txt" 2>&1 && command -v "$g" >/dev/null && { G=$g; break; }; done
    fi
    command -v intel_gpu_top >/dev/null || sudo apt-get install -y intel-gpu-tools >> "$OUT/apt.txt" 2>&1
    if [ -z "$G" ]; then echo "Could not install glmark2 - send $OUT/apt.txt"; exit 1; fi
    { echo "session: $XDG_SESSION_TYPE, test program: $G"; uname -r; glxinfo -B 2>/dev/null | head -20; } > "$OUT/system.txt"
    D=$(for d in /sys/kernel/debug/dri/*; do sudo grep -l "0000:00:02.0" "$d/name" 2>/dev/null && break; done | xargs -r dirname)
    [ -n "$D" ] && sudo cat "$D/i915_frequency_info" > "$OUT/freq-before.txt" 2>/dev/null
    TESTS="-b desktop:windows=4:effect=blur:blur-radius=5:passes=1:separable=true -b desktop:windows=4:effect=shadow -b texture -b build:use-vbo=true"
    echo "1/2 speed test (about 40 seconds)..."
    sudo intel_gpu_top -J -s 500 -o "$OUT/gpu-top.json" > /dev/null 2>&1 &
    TP=$!
    sleep 1
    $G --size 1280x800 $TESTS > "$OUT/glmark2.txt" 2>&1
    sudo kill $TP 2>/dev/null
    [ -n "$D" ] && sudo cat "$D/i915_frequency_info" > "$OUT/freq-after.txt" 2>/dev/null
    echo "2/2 recording Mesa's GPU commands (about 10 seconds)..."
    INTEL_DEBUG=bat $G --size 1280x800 -b desktop:windows=4:effect=blur:blur-radius=5:passes=1:separable=true:duration=1 \
        2>&1 >/dev/null | head -c 60000000 | gzip > "$OUT/mesa-batches.txt.gz"
    INTEL_DEBUG=bat $G --size 1280x800 -b desktop:windows=4:effect=shadow:duration=1 \
        2>&1 >/dev/null | head -c 30000000 | gzip > "$OUT/mesa-batches-shadow.txt.gz"
    grep -E "desktop|texture|build|Score" "$OUT/glmark2.txt"
    zip -qr "$OUT.zip" "$OUT" 2>/dev/null || tar czf "$OUT.tar.gz" "$OUT"
    echo; echo "== done: send $(ls -1 "$OUT".zip "$OUT".tar.gz 2>/dev/null | head -1) (in $(pwd))"
    exit 0
fi
if [ "$(id -u)" != 0 ]; then echo "Run with sudo: sudo bash irisxe-linux-info.sh $1"; exit 1; fi
LABEL="${1:-base}"
OUT="irisxe-linux-$LABEL-$(date +%H%M%S)"
mkdir -p "$OUT"
U="${SUDO_USER:-$(logname 2>/dev/null)}"

# tools (only installed if missing)
NEED=""
command -v intel_reg >/dev/null || NEED="$NEED intel-gpu-tools"
command -v vainfo >/dev/null || NEED="$NEED vainfo"
command -v edid-decode >/dev/null || NEED="$NEED edid-decode"
[ -e /usr/lib/x86_64-linux-gnu/dri/iHD_drv_video.so ] || NEED="$NEED intel-media-va-driver-non-free"
if [ -n "$NEED" ]; then
    echo "Installing:$NEED"
    apt-get install -y $NEED > "$OUT/apt.txt" 2>&1 || echo "(some tools could not be installed - continuing)"
fi

echo "Collecting (about 30 seconds)..."
{
    uname -a; cat /etc/os-release 2>/dev/null | head -3
    echo "== GPU"; lspci -nnk -s 00:02.0
    echo "== kernel command line"; cat /proc/cmdline
    echo "== session"; echo "XDG_SESSION_TYPE=$(sudo -u "$U" bash -lc 'echo $XDG_SESSION_TYPE' 2>/dev/null)"
} > "$OUT/system.txt" 2>&1
dmesg | grep -iE 'i915|drm|xe |dmc|guc|huc|hdmi|edp|vbt' > "$OUT/dmesg.txt" 2>&1

# debugfs of the Intel GPU (i915 or xe)
mount | grep -q debugfs || mount -t debugfs none /sys/kernel/debug 2>/dev/null
D=""
for d in /sys/kernel/debug/dri/*; do
    [ -f "$d/name" ] && grep -q "0000:00:02.0" "$d/name" && { D="$d"; break; }
done
echo "debugfs: ${D:-not found}" >> "$OUT/system.txt"
if [ -n "$D" ]; then
    mkdir -p "$OUT/debugfs"
    for f in i915_vbt i915_display_info i915_frequency_info i915_dmc_info i915_capabilities i915_engine_info \
             i915_edp_psr_status i915_power_domain_info i915_shared_dplls_info i915_ddb_info i915_cdclk_info \
             i915_dp_mst_info i915_lpsp_status i915_runtime_pm_status i915_gem_objects i915_sseu_status \
             i915_drrs_status i915_fbc_status gt/uc/guc_info gt/uc/huc_info gt/uc/guc_log_level \
             info clients gtt; do
        [ -e "$D/$f" ] && timeout 5 cat "$D/$f" > "$OUT/debugfs/$(echo "$f" | tr / _)" 2>/dev/null
    done
    # per-connector details (link rate, lanes, HDMI / DP setup)
    for c in "$D"/*-*; do
        [ -d "$c" ] || continue
        for f in "$c"/*; do timeout 3 cat "$f" > "$OUT/debugfs/conn_$(basename "$c")_$(basename "$f")" 2>/dev/null; done
    done
fi

# screens: EDID, modes, refresh rates
mkdir -p "$OUT/connectors"
for c in /sys/class/drm/card*-*; do
    n=$(basename "$c")
    { echo "status: $(cat "$c/status" 2>/dev/null)"; echo "enabled: $(cat "$c/enabled" 2>/dev/null)"; echo "modes:"; cat "$c/modes" 2>/dev/null; } > "$OUT/connectors/$n.txt"
    if [ -s "$c/edid" ]; then
        cp "$c/edid" "$OUT/connectors/$n.edid"
        command -v edid-decode >/dev/null && edid-decode "$c/edid" > "$OUT/connectors/$n-edid.txt" 2>&1
    fi
done
sudo -u "$U" bash -lc 'xrandr --verbose' > "$OUT/xrandr.txt" 2>&1

# video decoding: what Linux's Intel media driver offers on this GPU
sudo -u "$U" bash -lc 'vainfo --display drm --device /dev/dri/renderD128' > "$OUT/vainfo.txt" 2>&1

# full register dump of the GPU as Linux left it running (display, ports, clocks)
if command -v intel_reg >/dev/null; then
    timeout 60 intel_reg dump > "$OUT/intel_reg-dump.txt" 2>&1
    timeout 20 intel_reg dump --all > "$OUT/intel_reg-dump-all.txt" 2>&1
fi
timeout 10 intel_vbt_decode > "$OUT/vbt-decode.txt" 2>&1
[ -s "$OUT/vbt-decode.txt" ] || { [ -s "$OUT/debugfs/i915_vbt" ] && timeout 10 intel_vbt_decode --file "$OUT/debugfs/i915_vbt" > "$OUT/vbt-decode.txt" 2>&1; }
# firmware files Linux loads for this GPU
ls -la /lib/firmware/i915/ 2>/dev/null | grep -iE 'tgl|dg1|adl' > "$OUT/firmware.txt"

chown -R "$U" "$OUT" 2>/dev/null
zip -qr "$OUT.zip" "$OUT" 2>/dev/null || tar czf "$OUT.tar.gz" "$OUT"
chown "$U" "$OUT".* 2>/dev/null
echo
echo "== done: send $(ls -1 "$OUT".zip "$OUT".tar.gz 2>/dev/null | head -1) (in $(pwd))"
