#!/bin/bash
# IrisXe animation test (v0.70.13). Changes nothing permanently: it measures how smooth window animations are.
# It opens a Finder window and minimizes / restores it 6 times by itself (the Dock "genie" animation), twice:
#   round 1: with the current settings
#   round 2: with WindowServer's GPU work running in the background again (debug.irisxe_async=2, the setting before
#            v0.69.6 - it may show short line flashes during this round; the setting is put back afterwards)
# For each round it records the frames per second our display pipe saw, how long each GPU command buffer took,
# the GPU clock, and (round 1) where WindowServer spends its CPU time.
#     sudo bash irisxe-animtest.sh
# The first time, macOS asks "Terminal wants to control Finder" - click OK (needed to minimize the window).
# Don't touch the mouse or keyboard while it runs (about 1 minute).
cd "$(dirname "$0")" || exit 1
if [ "$(id -u)" != 0 ]; then echo "Run with sudo: sudo bash irisxe-animtest.sh"; exit 1; fi
U=$(stat -f %Su /dev/console)
OUT="irisxe-anim-$(date +%H%M%S)"
mkdir -p "$OUT"
ASYNC0=$(sysctl -n debug.irisxe_async 2>/dev/null)
WS=$(pgrep -x WindowServer | head -1)

props() {
    ioreg -l -w0 | grep -E '"IrisXe-(FrameTiming|KernelTiming|AsyncState|GPUFreq|DrawPhases|Resets|HungDraws)"' | sed -E 's/^[ |]*//'
}
osa() { sudo -u "$U" osascript -e "$1" 2>&1; }

# a Finder window to animate
osa 'tell application "Finder" to activate' > /dev/null
osa 'tell application "Finder" to make new Finder window to (path to home folder)' > /dev/null
sleep 2
if ! osa 'tell application "Finder" to get collapsed of window 1' | grep -qE 'true|false'; then
    echo "Could not control Finder. Allow it in System Settings > Privacy & Security > Automation (Terminal > Finder),"
    echo "then run this again."
    exit 1
fi

round() {   # $1 = round name
    sysctl debug.irisxe_timing=1 > /dev/null 2>&1
    local t0=$(date +%s)
    for i in 1 2 3 4 5 6; do
        osa 'tell application "Finder" to set collapsed of window 1 to true' > /dev/null
        sleep 1.3
        osa 'tell application "Finder" to set collapsed of window 1 to false' > /dev/null
        sleep 1.3
    done
    echo "== $1 ($(( $(date +%s) - t0 )) s)" >> "$OUT/results.txt"
    props >> "$OUT/results.txt"
    echo >> "$OUT/results.txt"
}

{ sw_vers; kextstat 2>/dev/null | grep -i irisxe | awk '{print $6, $7}'; echo "async at start: $ASYNC0"
  echo "display: $(system_profiler SPDisplaysDataType 2>/dev/null | grep -E 'Resolution|UI Looks' | tr -s ' ' | tr '\n' ' ')"; } > "$OUT/info.txt"

echo "== round 1 of 2: current settings (don't touch anything)..."
if [ -n "$WS" ]; then sample "$WS" 10 1 -mayDie -file "$OUT/windowserver-sample.txt" > /dev/null 2>&1 & fi
SP=$!
top -l 4 -s 3 -n 12 -o cpu -stats pid,command,cpu,threads > "$OUT/top.txt" &
TP=$!
round "round 1: async $ASYNC0 (current)"
wait $SP $TP 2>/dev/null

# v0.70.13: frame timeline - every step of every frame with a time stamp, 3 minimize / restore cycles
if sysctl -n debug.irisxe_trace > /dev/null 2>&1; then
    echo "== timeline: 3 more minimize / restore cycles (don't touch anything)..."
    sysctl debug.irisxe_trace=1 > /dev/null 2>&1
    for i in 1 2 3; do
        osa 'tell application "Finder" to set collapsed of window 1 to true' > /dev/null
        sleep 1.3
        osa 'tell application "Finder" to set collapsed of window 1 to false' > /dev/null
        sleep 1.3
    done
    sysctl debug.irisxe_trace=0 > /dev/null 2>&1
    sleep 1
    ioreg -l -w0 | grep -o '"IrisXe-Trace" = "[^"]*"' > "$OUT/timeline.txt"
    echo "timeline: $(wc -c < "$OUT/timeline.txt") bytes" >> "$OUT/info.txt"
fi

echo "== round 2 of 2: WindowServer GPU work in the background (async 2)..."
sysctl debug.irisxe_async=2 > /dev/null 2>&1
round "round 2: async 2"
sysctl debug.irisxe_async="${ASYNC0:-1}" > /dev/null 2>&1
echo "async put back to $(sysctl -n debug.irisxe_async 2>/dev/null)" >> "$OUT/info.txt"

osa 'tell application "Finder" to close window 1' > /dev/null
echo
grep -E '^== ' "$OUT/results.txt" | while read -r l; do echo "$l"; done
grep -oE 'moving: [^|]*' "$OUT/results.txt"
echo
read -r -p "Did round 2 look smoother than round 1? (yes / no / same) " a; echo "round 2 smoother: $a" >> "$OUT/info.txt"
read -r -p "Did you see line flashes in round 2? (yes / no) " a; echo "line flashes in round 2: $a" >> "$OUT/info.txt"
zip -qr "$OUT.zip" "$OUT"
chown "$U" "$OUT.zip" 2>/dev/null
echo "== done: send $(pwd)/$OUT.zip"
