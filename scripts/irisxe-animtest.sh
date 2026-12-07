#!/bin/bash
# IrisXe animation test (v0.70.27). Measures how smooth window animations are and tests the next speed fix, in one run.
# It opens a Finder window and minimizes / restores it 6 times by itself (the Dock "genie" animation), three times:
#   round 1: the current default (debug.irisxe_lean=4: no GPU stops between draws)
#   round 2: "fill read": opaque draws read the old pixels first, the GPU then writes whole cache lines (debug.irisxe_fillread=1)
#   round 3: fill read + WindowServer's draws merged into bigger jobs (debug.irisxe_wsmerge=1)
# Everything is put back afterwards.
# For each round: frames per second, the GPU clock, a timeline of every step of the first 3 cycles (each GPU job,
# copy, hand-over to the screen, screen refresh), and in round 1 where WindowServer spends its CPU time.
#     sudo bash irisxe-animtest.sh
# The first time, macOS asks "Terminal wants to control Finder" - click OK (needed to minimize the window).
# Don't touch the mouse or keyboard while it runs (about 1-2 minutes).
cd "$(dirname "$0")" || exit 1
if [ "$(id -u)" != 0 ]; then echo "Run with sudo: sudo bash irisxe-animtest.sh"; exit 1; fi
U=$(stat -f %Su /dev/console)
OUT="irisxe-anim-$(date +%H%M%S)"
mkdir -p "$OUT"
BATCH0=$(sysctl -n debug.irisxe_batch 2>/dev/null)
MERGE0=$(sysctl -n debug.irisxe_wsmerge 2>/dev/null)
QUEUE0=$(sysctl -n debug.irisxe_queue 2>/dev/null)
LEAN0=$(sysctl -n debug.irisxe_lean 2>/dev/null)
FILL0=$(sysctl -n debug.irisxe_fillread 2>/dev/null)
# the batch size and background completion switch on 90 s after boot: measure after that
UP=$(( $(date +%s) - $(sysctl -n kern.boottime | sed -E 's/^[{] sec = ([0-9]+),.*/\1/') ))
if [ "$UP" -lt 300 ]; then
    echo "The Mac started $UP seconds ago. Waiting $((300 - UP)) seconds so the startup work is done..."
    sleep $((300 - UP))
fi
# v0.70.21: and until the Mac is quiet (the 5 Dec run had load 11 and was slower in every round): up to 3 minutes
# v0.70.25: the 1-minute load below 3 (6 Dec runs had 5-minute loads of 8-9: every round slower): up to 5 minutes
for i in $(seq 1 60); do
    L=$(sysctl -n vm.loadavg | awk '{print int($2)}')
    [ "$L" -lt 3 ] && break
    [ "$i" = 1 ] && echo "The Mac is still busy (load $L). Waiting until it is quiet (up to 5 minutes)..."
    sleep 5
done
WS=$(pgrep -x WindowServer | head -1)

props() {
    ioreg -l -w0 | grep -E '"IrisXe-(FrameTiming|KernelTiming|AsyncState|GPUFreq|DrawPhases|Resets|HungDraws|Queue|DrawPerf|Hang|GPUStatus)"' | sed -E 's/^[ |]*//'
}
osa() { sudo -u "$U" osascript -e "$1" 2>&1; }
cycle() {
    osa 'tell application "Finder" to set collapsed of window 1 to true' > /dev/null
    sleep 1.3
    osa 'tell application "Finder" to set collapsed of window 1 to false' > /dev/null
    sleep 1.3
}

# a Finder window to animate
osa 'tell application "Finder" to activate' > /dev/null
osa 'tell application "Finder" to make new Finder window to (path to home folder)' > /dev/null
sleep 2
if ! osa 'tell application "Finder" to get collapsed of window 1' | grep -qE 'true|false'; then
    echo "Could not control Finder. Allow it in System Settings > Privacy & Security > Automation (Terminal > Finder),"
    echo "then run this again."
    exit 1
fi

round() {   # $1 = number, $2 = name
    sysctl debug.irisxe_timing=1 > /dev/null 2>&1
    sysctl debug.irisxe_trace=1 > /dev/null 2>&1
    cycle; cycle; cycle
    sysctl debug.irisxe_trace=0 > /dev/null 2>&1
    sleep 0.5
    ioreg -l -w0 | grep -o '"IrisXe-Trace" = "[^"]*"' > "$OUT/timeline-$1.txt"
    cycle; cycle; cycle
    echo "== round $1: $2" >> "$OUT/results.txt"
    props >> "$OUT/results.txt"
    echo >> "$OUT/results.txt"
}

{ sw_vers; kextstat 2>/dev/null | grep -i irisxe | awk '{print $6, $7}'
  echo "async $(sysctl -n debug.irisxe_async 2>/dev/null), wspipe $(sysctl -n debug.irisxe_wspipe 2>/dev/null), flush $(sysctl -n debug.irisxe_flush 2>/dev/null), lean $(sysctl -n debug.irisxe_lean 2>/dev/null), batch at start: $BATCH0, wsmerge at start: $MERGE0, queue at start: $QUEUE0, lean at start: $LEAN0, load: $(sysctl -n vm.loadavg), uptime: $(uptime)"
  echo "display: $(system_profiler SPDisplaysDataType 2>/dev/null | grep -E 'Resolution|UI Looks' | tr -s ' ' | tr '\n' ' ')"; } > "$OUT/info.txt"

echo "== round 1 of 3: the current default (don't touch anything)..."
sysctl debug.irisxe_wsmerge=0 > /dev/null 2>&1
sysctl debug.irisxe_queue=0 > /dev/null 2>&1
sysctl debug.irisxe_lean=4 > /dev/null 2>&1
if [ -n "$WS" ]; then sample "$WS" 10 1 -mayDie -file "$OUT/windowserver-sample.txt" > /dev/null 2>&1 & fi
SP=$!
top -l 4 -s 3 -n 12 -o cpu -stats pid,command,cpu,threads > "$OUT/top.txt" &
TP=$!
round 1 "current default (lean 4, batch $BATCH0, merge 0)"
wait $SP $TP 2>/dev/null

echo "== round 2 of 3: fill read (don't touch anything)..."
sysctl debug.irisxe_fillread=1 > /dev/null 2>&1
round 2 "lean 4, fill read 1, merge 0"
echo "== round 3 of 3: fill read + merged draws (don't touch anything)..."
sysctl debug.irisxe_wsmerge=1 > /dev/null 2>&1
round 3 "lean 4, fill read 1, merge 1"
sysctl debug.irisxe_fillread="${FILL0:-0}" > /dev/null 2>&1
sysctl debug.irisxe_lean="${LEAN0:-4}" > /dev/null 2>&1
sysctl debug.irisxe_queue="${QUEUE0:-0}" > /dev/null 2>&1
sysctl debug.irisxe_wsmerge="${MERGE0:-0}" > /dev/null 2>&1
echo "lean put back to $(sysctl -n debug.irisxe_lean 2>/dev/null), queue to $(sysctl -n debug.irisxe_queue 2>/dev/null), wsmerge to $(sysctl -n debug.irisxe_wsmerge 2>/dev/null)" >> "$OUT/info.txt"

osa 'tell application "Finder" to close window 1' > /dev/null
echo
grep -E '^== ' "$OUT/results.txt" | while read -r l; do echo "$l"; done
grep -oE 'moving: [^|]*' "$OUT/results.txt"
echo
read -r -p "Which round looked smoothest? (1 / 2 / 3 / same) " a; echo "smoothest round: $a" >> "$OUT/info.txt"
read -r -p "Did you see line flashes, flicker or broken pictures? (no / round 2 / round 3) " a; echo "problems: $a" >> "$OUT/info.txt"
zip -qr "$OUT.zip" "$OUT"
chown "$U" "$OUT.zip" 2>/dev/null
echo "== done: send $(pwd)/$OUT.zip"
