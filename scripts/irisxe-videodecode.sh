#!/bin/bash
# IrisXe hardware video decoding test (H.264 on Tiger Lake's video engine VCS0).
# Apple's Ice Lake video driver is allowed to use our decoder for ONE boot (the switch erases itself at the start of
# that boot, so the boot after it is normal again). On that boot this script goes through the stages live - no more
# restarts:
#   stage A  sudo sysctl debug.irisxe_video=1   video engine self-test: 100 jobs + a forced hang that must recover
#   stage B  sudo sysctl debug.irisxe_video=2   real decoding on VCS0, the first jobs recorded
#   stage C  sudo sysctl debug.irisxe_video=3   real decoding, no recording (speed)
# Any GPU timeout resets the video engine only (the desktop keeps running); after 3 timeouts decoding switches itself
# off for the rest of the boot and apps decode in software again.
#   (v0.70.0: decoding is on at every boot; "prepare" is no longer needed)
#   sudo bash irisxe-videodecode.sh           after that restart: run the stages, collect everything in a zip
cd "$(dirname "$0")" || exit 1
if [ "$(id -u)" != 0 ]; then echo "Run with sudo: sudo bash irisxe-videodecode.sh $1"; exit 1; fi
if [ "$1" = prepare ]; then
    echo "Hardware video decoding is on at every boot - no 'prepare' needed. Just run: sudo bash irisxe-videodecode.sh"
    exit 0
fi
# v0.70.32: sudo bash irisxe-videodecode.sh v32 movie.mp4   - the whole v0.70.32 check in one run (about 2 minutes):
#   1 refresh rate (what the driver read from the panel), 2 QuickTime Player plays the movie 8 s by itself (built-in
#   list: hardware without NVRAM irisxe-apps?), 3 HEVC record: HEVC offered for this test only (debug.irisxe_hevc=1),
#   HEVC clips decoded, Apple's HEVC commands recorded (NOT run on the GPU), then HEVC off again. No restart.
if [ "$1" = v32 ]; then
    U=$(stat -f %Su /dev/console)
    MOVIE="$2"
    if [ -z "$MOVIE" ] || [ ! -f "$MOVIE" ]; then echo "Name a movie file: sudo bash irisxe-videodecode.sh v32 (then drag the .mp4 into Terminal)"; exit 1; fi
    OUT="irisxe-v32-$(date +%H%M%S)"
    mkdir -p "$OUT"; chown "$U" "$OUT"
    chmod +x ./irisxe-vtdecode; xattr -c ./irisxe-vtdecode 2>/dev/null
    vjobs() { ioreg -l -w0 | grep -o '"IrisXe-VideoDecode" = "[^"]*"' | head -1 | sed -E 's/.*jobs run ([0-9]+).*/\1/'; }
    echo "1/3 refresh rate"
    {
        sw_vers; kextstat 2>/dev/null | grep -i irisxe | awk '{print $6, $7}'
        echo "NVRAM irisxe-apps: $(nvram irisxe-apps 2>/dev/null | cut -f2)"
        ioreg -l -w0 | grep -oE '"(IrisXe-Apps|IrisXe-Refresh|IrisXe-FrameUS|IrisXe-LinkConfig)" = ("[^"]*"|[0-9]+)'
        ioreg -l -w0 | grep -oE '"IrisXe-DisplayPipe[A-Za-z]*" = "[^"]*"' | head -3
    } > "$OUT/info.txt" 2>&1
    grep -E "IrisXe-Refresh|IrisXe-FrameUS" "$OUT/info.txt"
    echo "2/3 QuickTime Player (opens, plays 8 seconds, closes by itself - don't touch anything)"
    J0=$(vjobs)
    sudo -u "$U" open -a "QuickTime Player" "$MOVIE"
    sleep 3
    sudo -u "$U" osascript -e 'tell application "QuickTime Player" to play document 1' > /dev/null 2>&1
    sleep 4
    top -l 2 -s 2 -n 8 -o cpu -stats command,cpu > "$OUT/qt-cpu.txt" 2>&1
    J1=$(vjobs)
    sudo -u "$U" osascript -e 'tell application "QuickTime Player" to quit' > /dev/null 2>&1
    if [ -n "$J0" ] && [ -n "$J1" ] && [ "$J1" -gt "$J0" ]; then R="HARDWARE"; else R="software"; fi
    echo "    QuickTime Player: hardware jobs $J0 -> $J1: $R" | tee "$OUT/result.txt"
    echo "3/3 HEVC record (about 1 minute)"
    sysctl debug.irisxe_hevc=1 > /dev/null 2>&1 || echo "    debug.irisxe_hevc missing: is v0.70.32 installed?" | tee -a "$OUT/result.txt"
    sleep 1
    sudo -u "$U" ./irisxe-vtdecode --hevc "$MOVIE" "$OUT" 2>&1 | tee "$OUT/hevc.txt"
    sleep 1
    ioreg -l -w0 | grep -oE '"IrisXe-VideoRec[0-9]+" = "[^"]*"' | sed -E 's/^"IrisXe-VideoRec([0-9]+)"/\1 &/' | sort -n | cut -d' ' -f2- > "$OUT/hevc-record.txt"
    ioreg -l -w0 | grep -oE '"(IrisXe-VideoHEVC|IrisXe-VideoDecode|IrisXe-VideoSummary|IrisXe-VideoCounts|IOGVAHEVCDecode)" = "[^"]*"' >> "$OUT/info.txt"
    sysctl debug.irisxe_hevc=0 > /dev/null 2>&1
    ioreg -l -w0 | grep -oE '"IrisXe-VideoHEVC" = "[^"]*"' | tee -a "$OUT/result.txt"
    echo "    HEVC record: $(grep -o '#hevc stream' "$OUT/hevc-record.txt" | wc -l | tr -d ' ') streams" | tee -a "$OUT/result.txt"
    chown -R "$U" "$OUT"; zip -qr "$OUT.zip" "$OUT" && chown "$U" "$OUT.zip"
    echo; echo "== done: send $OUT.zip (in $(pwd))"
    exit 0
fi
# v0.70.31: sudo bash irisxe-videodecode.sh safari movie.mp4  (v0.70.31c: + sandbox rules, log since start)
#   Does Safari decode on the GPU? Checks the app list (NVRAM irisxe-apps -> IrisXe-Apps, must name
#   com.apple.WebKit.GPU and be active since the last restart), opens the movie in Safari for 12 s, counts our
#   hardware jobs, and records what our Metal driver and Safari's sandbox say in Safari's video process.
#   No restart needed if the list is already active. Safari opens the movie and the tab is closed afterwards.
if [ "$1" = safari ]; then
    U=$(stat -f %Su /dev/console)
    MOVIE="$2"
    if [ -z "$MOVIE" ] || [ ! -f "$MOVIE" ]; then echo "Name a movie file: sudo bash irisxe-videodecode.sh safari (then drag the .mp4 into Terminal)"; exit 1; fi
    OUT="irisxe-videosafari-$(date +%H%M%S)"
    mkdir -p "$OUT"; chown "$U" "$OUT"
    vjobs() { ioreg -l -w0 | grep -o '"IrisXe-VideoDecode" = "[^"]*"' | head -1 | sed -E 's/.*jobs run ([0-9]+).*/\1/'; }
    {
        sw_vers; kextstat 2>/dev/null | grep -i irisxe | awk '{print $6, $7}'
        echo "NVRAM irisxe-apps: $(nvram irisxe-apps 2>/dev/null | cut -f2)"
        echo "active list: $(ioreg -l -w0 | grep -o '"IrisXe-Apps" = "[^"]*"' | head -1)"
    } > "$OUT/info.txt"
    cat "$OUT/info.txt"
    case "$(ioreg -l -w0 | grep -o '"IrisXe-Apps" = "[^"]*"' | head -1)" in
        *com.apple.WebKit.GPU*) ;;
        *) if nvram irisxe-apps 2>/dev/null | grep -q com.apple.WebKit.GPU; then
               echo; echo "Safari is in NVRAM but not active yet: restart the Mac, then run this again."; exit 1
           fi
           echo; echo "Adding Safari's video process to the list. Restart the Mac, then run this again."
           nvram irisxe-apps="$(nvram irisxe-apps 2>/dev/null | cut -f2) com.apple.WebKit.GPU"
           exit 1 ;;
    esac
    echo "Playing the movie in Safari for 12 seconds - don't touch anything..."
    # Safari's video process may not send messages to a live 'log stream' (its sandbox blocks diagnosticd), so the
    # saved log is read afterwards with 'log show', and the libraries loaded in that process are listed with lsof.
    T0=$(date "+%Y-%m-%d %H:%M:%S")
    J0=$(vjobs)
    sudo -u "$U" open -a Safari "$MOVIE"
    sleep 6
    GP=$(pgrep -f 'WebKit.GPU.xpc' | tr '\n' ' ')
    {
        echo "Safari video process pids: ${GP:-none}"
        for P in $GP; do lsof -p "$P" 2>/dev/null | awk '{print $NF}'; done | grep -iE 'GPUBundles|MTLDriver|GVA|VideoToolbox|VTDecoder|IrisXe|AppleIntel|AppleVA' | sort | uniq -c
    } > "$OUT/gpu-process.txt"
    # v0.70.31c: Safari's own sandbox rules for its video process, and everything that process said about Metal / GPU
    # devices since it started (our driver never loaded there: why?)
    find /System/Volumes/Preboot/Cryptexes/App/System/Library/StagedFrameworks/Safari /System/Library/Frameworks/WebKit.framework \
        /System/Library/PrivateFrameworks/WebKit.framework -name '*GPU*.sb' 2>/dev/null | while read -r F; do cp "$F" "$OUT/"; done
    for P in $GP; do
        PS=$(date -j -f "%a %b %d %T %Y" "$(ps -o lstart= -p "$P" | sed 's/  */ /g')" "+%Y-%m-%d %H:%M:%S" 2>/dev/null)
        echo "pid $P started $PS" >> "$OUT/gpu-process.txt"
        [ -n "$PS" ] && log show --debug --info --style compact --start "$PS" --predicate "processID == $P OR (eventMessage CONTAINS \"($P)\" AND eventMessage CONTAINS \"deny\")" 2>/dev/null \
            | grep -iE 'metal|MTL|GPUBundle|IOAccel|IrisXe|device|deny|sandbox|videotoolbox|decoder|IOGVA|AppleGVA' | grep -v diagnosticd | head -400 > "$OUT/gpu-process-$P-start.txt"
    done
    sleep 6
    J1=$(vjobs)
    top -l 2 -s 2 -n 10 -o cpu -stats pid,command,cpu > "$OUT/cpu.txt" 2>&1
    sudo -u "$U" osascript -e 'tell application "Safari" to close current tab of front window' > /dev/null 2>&1
    sleep 1
    log show --debug --info --style compact --start "$T0" --predicate 'process == "com.apple.WebKit.GPU" OR process == "VTDecoderXPCService" OR eventMessage CONTAINS "IrisXeMTL" OR subsystem BEGINSWITH "com.apple.videotoolbox" OR subsystem BEGINSWITH "com.apple.coremedia"' 2>&1 | grep -vE "IrisXeMTL: (draw|new|texture)" > "$OUT/safari-log.txt"
    if [ -n "$J0" ] && [ -n "$J1" ] && [ "$J1" -gt "$J0" ]; then R="HARDWARE (GPU)"; else R="software (processor)"; fi
    {
        echo "Safari: hardware jobs $J0 -> $J1: $R"
        echo "our Metal driver decisions:"; grep -E "IrisXeMTL: (not )?enabled" "$OUT/safari-log.txt" | sed -E 's/^.*IrisXeMTL: //' | sort | uniq -c
        echo "libraries in Safari's video process:"; cat "$OUT/gpu-process.txt"
        echo "messages from Safari's video process: $(grep -c 'com.apple.WebKit.GPU\[' "$OUT/safari-log.txt")"
        echo "sandbox denials (not the log ones):"; log show --start "$T0" --predicate 'eventMessage CONTAINS "WebKit.GPU" AND eventMessage CONTAINS "deny"' 2>/dev/null | grep -v diagnosticd | sed -E 's/^.*(deny\([0-9]\) .*)$/\1/' | sort | uniq -c | sort -rn | head -15
    } | tee "$OUT/result.txt"
    chown -R "$U" "$OUT"; zip -qr "$OUT.zip" "$OUT" && chown "$U" "$OUT.zip"
    echo; echo "== done: send $OUT.zip (in $(pwd))"
    exit 0
fi
# v0.70.28: sudo bash irisxe-videodecode.sh qt movie.mp4
#   Why does QuickTime Player decode in software? Plays the movie 5 s each way with our tool (video outputs in three
#   formats, AVPlayerLayer in a window, under a Metal layer) counting our hardware jobs, then QuickTime Player itself
#   (opened and played by AppleScript, 8 s) with the decoder log recorded. No restart. About 1 minute; QuickTime opens
#   and closes by itself - don't touch anything.
if [ "$1" = qt ]; then
    U=$(stat -f %Su /dev/console)
    MOVIE="$2"
    if [ -z "$MOVIE" ] || [ ! -f "$MOVIE" ]; then echo "Name a movie file: sudo bash irisxe-videodecode.sh qt ~/Downloads/movie.mp4 (drag the file into Terminal)"; exit 1; fi
    OUT="irisxe-videoqt-$(date +%H%M%S)"
    mkdir -p "$OUT"; chown "$U" "$OUT"
    chmod +x ./irisxe-vtdecode; xattr -c ./irisxe-vtdecode 2>/dev/null
    vjobs() { ioreg -l -w0 | grep -o '"IrisXe-VideoDecode" = "[^"]*"' | head -1 | sed -E 's/.*jobs run ([0-9]+).*/\1/'; }
    vnorun() { ioreg -l -w0 | grep -o '"IrisXe-VideoDecode" = "[^"]*"' | head -1 | sed -E 's/.*not run: ([0-9]+).*/\1/'; }   # v0.70.29
    { sw_vers; kextstat 2>/dev/null | grep -i irisxe | awk '{print $6, $7}'; ioreg -l -w0 | grep -oE '"IrisXe-(Video|VideoDecode)" = "[^"]*"'; } > "$OUT/info.txt"
    echo "1/2 our tool, 5 playback ways (about 30 seconds)..."
    N0=$(vnorun)
    sudo -u "$U" ./irisxe-vtdecode --paths "$MOVIE" 2>&1 | tee "$OUT/paths.txt"
    N1=$(vnorun)
    echo "    jobs not run during our tool: $N0 -> $N1" | tee -a "$OUT/paths.txt"
    echo "2/2 QuickTime Player itself (about 15 seconds, it opens and closes by itself)..."
    log stream --level debug --style compact --predicate 'subsystem BEGINSWITH "com.apple.coremedia" OR subsystem BEGINSWITH "com.apple.videotoolbox" OR subsystem BEGINSWITH "com.apple.gva" OR process == "VTDecoderXPCService" OR senderImagePath CONTAINS "AppleGVA" OR senderImagePath CONTAINS "IrisXe"' > "$OUT/qt-log.txt" 2>&1 &
    LP=$!
    sleep 1
    J0=$(vjobs)
    sudo -u "$U" open -a "QuickTime Player" "$MOVIE"
    sleep 3
    sudo -u "$U" osascript -e 'tell application "QuickTime Player" to play document 1' > /dev/null 2>&1
    sleep 2
    top -l 3 -s 2 -n 8 -o cpu -stats command,cpu > "$OUT/qt-cpu.txt" 2>&1
    J1=$(vjobs)
    sudo -u "$U" osascript -e 'tell application "QuickTime Player" to quit' > /dev/null 2>&1
    sleep 1
    kill $LP 2>/dev/null
    if [ -n "$J0" ] && [ -n "$J1" ] && [ "$J1" -gt "$J0" ]; then R="HARDWARE"; else R="software"; fi
    echo "    QuickTime Player: hardware jobs $J0 -> $J1: $R, jobs not run $N1 -> $(vnorun)" | tee -a "$OUT/paths.txt"
    ioreg -l -w0 | grep -oE '"IrisXe-(VideoDecode|VideoEngine|VideoUnresolved)" = "[^"]*"' >> "$OUT/info.txt"
    chown -R "$U" "$OUT"; zip -qr "$OUT.zip" "$OUT" && chown "$U" "$OUT.zip"
    echo; echo "== done: send $OUT.zip (in $(pwd))"
    exit 0
fi
# v0.70.7: sudo bash irisxe-videodecode.sh choice [movie.mp4]
#   QuickTime decoded an H.264 movie in software although our hardware decoder decodes the same file bit-exact.
#   This shows which decoder VideoToolbox picks when hardware is only allowed (not required), the GPU ids involved,
#   and plays the movie with AVPlayer (QuickTime's way) for 4 seconds while counting our hardware jobs. No restart.
if [ "$1" = choice ]; then
    U=$(stat -f %Su /dev/console)
    OUT="irisxe-videochoice-$(date +%H%M%S).txt"
    chmod +x ./irisxe-vtdecode; xattr -c ./irisxe-vtdecode 2>/dev/null
    MOVIE="$2"
    if [ -n "$MOVIE" ] && [ ! -f "$MOVIE" ]; then echo "No such movie file: $MOVIE (drag the file into Terminal to get its path)"; MOVIE=""; fi
    echo "Checking - about 30 seconds..."
    { kextstat 2>/dev/null | grep -i irisxe | awk '{print $6, $7}'; sudo -u "$U" ./irisxe-vtdecode --choice "$MOVIE" 2>&1; } | tee "$OUT"
    chown "$U" "$OUT"
    echo; echo "== done: send $OUT (in $(pwd))"
    exit 0
fi
# v0.70.6: sudo bash irisxe-videodecode.sh compare [movie.mp4]   (after the normal run)
#   decodes the same frames with the software and the hardware decoder and compares them picture by picture:
#   640x480 Main, 1920x1080 Main, 1920x1080 High + B-frames, and the first 60 frames of the movie if you name one.
if [ "$1" = compare ]; then
    case "$(ioreg -l -w0 | grep -o '"IrisXe-Video" = "[^"]*"' | head -1)" in *"VideoToolbox uses our decoder"*) ;; *)
        echo "Hardware video decoding is off on this boot (boot-arg -irisxenovideo?) - nothing to compare."; exit 1 ;; esac
    U=$(stat -f %Su /dev/console)
    OUT="irisxe-videocompare-$(date +%H%M%S)"
    mkdir -p "$OUT"; chown "$U" "$OUT"
    chmod +x ./irisxe-vtdecode; xattr -c ./irisxe-vtdecode 2>/dev/null
    sysctl debug.irisxe_video=3
    MOVIE="$2"
    if [ -n "$MOVIE" ] && [ ! -f "$MOVIE" ]; then echo "No such movie file: $MOVIE (drag the file into Terminal to get its path)"; MOVIE=""; fi
    echo "Comparing - this takes about a minute..."
    sudo -u "$U" ./irisxe-vtdecode --compare "$MOVIE" "$OUT" 2>&1 | tee "$OUT/compare.txt"
    ioreg -l -w0 | grep -oE '"IrisXe-(VideoDecode|VideoEngine)" = "[^"]*"' >> "$OUT/compare.txt"
    chown -R "$U" "$OUT"; zip -qr "$OUT.zip" "$OUT" && chown "$U" "$OUT.zip"
    echo; echo "== done: send $OUT.zip (in $(pwd))"
    exit 0
fi
# v0.70.4: sudo bash irisxe-videodecode.sh cpu
#   play a video in QuickTime Player (in a window, not full screen) and start this: for 20 seconds it records the CPU
#   used by the video apps and by the kernel, and how long our driver needs per frame to copy the picture.
if [ "$1" = cpu ]; then
    U=$(stat -f %Su /dev/console)
    OUT="irisxe-videocpu-$(date +%H%M%S).txt"
    dec() { ioreg -l -w0 | grep -oE '"IrisXe-Video(Decode|Engine)" = "[^"]*"' | head -2; }
    {
        echo "== versions"; kextstat 2>/dev/null | grep -i irisxe | awk '{print $6, $7}'
        echo "== before"; dec
        echo "== CPU every 2 seconds (% of one core)"
        for i in 1 2 3 4 5 6 7 8 9 10; do
            ps -Ao %cpu,comm | grep -E "VTDecoder|QuickTime|WindowServer|kernel_task" | grep -v grep | awk '{c=$1; $1=""; n=$0; sub(".*/","",n); printf "%s%% %s | ", c, n} END {print ""}'
            sleep 2
        done
        echo "== after"; dec
    } 2>&1 | tee "$OUT"
    chown "$U" "$OUT"
    echo; echo "== done: send $OUT (in $(pwd))"
    exit 0
fi
if ! sysctl -n debug.irisxe_video > /dev/null 2>&1; then
    echo "IrisXeAccel is too old: run bash install-all.sh from this release, allow it in Privacy & Security, restart, run this again."
    exit 1
fi
U=$(stat -f %Su /dev/console)
OUT="irisxe-videodecode-$(date +%H%M%S)"
mkdir -p "$OUT"
props() { ioreg -l -w0 | grep -oE '"(IrisXe-Video|IrisXe-VideoDecode|IrisXe-VideoEngine|IrisXe-VideoSelfTest|IrisXe-VideoSummary|IrisXe-VideoCounts|IODVDBundleName)" = "?[^"]*"?' ; }
ST=$(ioreg -l -w0 | grep -o '"IrisXe-Video" = "[^"]*"' | head -1)
echo "$ST"
START=$(date "+%Y-%m-%d %H:%M:%S")
chmod +x ./irisxe-vtdecode; xattr -c ./irisxe-vtdecode 2>/dev/null
{
    echo "== versions"; kextstat 2>/dev/null | grep -i irisxe | awk '{print $6, $7}'
    echo "== stage A: video engine self-test"
    sysctl debug.irisxe_video=1
    ioreg -l -w0 | grep -o '"IrisXe-VideoSelfTest" = "[^"]*"'
} 2>&1 | tee "$OUT/stage-a.txt"
SELF=$(ioreg -l -w0 | grep -o '"IrisXe-VideoSelfTest" = "[^"]*"')
case "$SELF" in
    *"100/100 ok"*"job after the reset: ok"*) A_OK=1 ;;
    *) A_OK=0 ;;
esac
case "$ST" in *"VideoToolbox uses our decoder"*) TESTBOOT=1 ;; *) TESTBOOT=0 ;; esac
if [ "$A_OK" = 1 ] && [ "$TESTBOOT" = 1 ]; then
    {
        echo "== stage B: decoding on the video engine, first jobs recorded (10 s clip)"
        sysctl debug.irisxe_video=2
        sudo -u "$U" ./irisxe-vtdecode 10 2>&1
        sleep 1
        props
        echo "== stage C: decoding, no recording (10 s clip)"
        sysctl debug.irisxe_video=3
        sudo -u "$U" ./irisxe-vtdecode 10 2>&1
        sleep 1
        props
    } 2>&1 | tee "$OUT/stages-bc.txt"
    echo
    echo "Hardware decoding stays on (stage 3, the default): QuickTime, Safari and other apps use it."
elif [ "$A_OK" != 1 ]; then
    echo "== stage A did not pass: stages B and C are skipped (nothing ran on the video engine for real)." | tee -a "$OUT/stage-a.txt"
else
    echo "== stage A passed. Hardware video decoding is off on this boot (boot-arg -irisxenovideo): stages B and C skipped." | tee -a "$OUT/stage-a.txt"
fi
props > "$OUT/accel-properties.txt"
ioreg -l -w0 | grep -oE '"IrisXe-VideoRec[0-9]+" = "[^"]*"' | sed -E 's/^"IrisXe-VideoRec([0-9]+)"/\1 &/' | sort -n | cut -d' ' -f2- > "$OUT/record.txt"
ioreg -l -w0 -r -c IrisXeProbe -d 1 | grep -E "IrisXe-(Video|VCS|Resets)" > "$OUT/core-properties.txt" 2>&1
log show --start "$START" --predicate 'process CONTAINS "VTDecoder" OR process CONTAINS "irisxe-vtdecode" OR sender CONTAINS "AppleGVA" OR sender CONTAINS "IrisXe" OR sender CONTAINS "VADriver" OR eventMessage CONTAINS "GVA"' \
    2>&1 | grep -iE "GVA|AVD|error|fail|video|VCS|hang|reset|decoder" | grep -v "IrisXeMTL: \(newBuffer\|texture\|IOSurface\)" | tail -600 > "$OUT/log.txt"
log show --last boot --predicate 'sender == "IOAcceleratorFamily2" OR eventMessage CONTAINS "IOAccelContext2"' 2>&1 | tail -200 > "$OUT/kernel-family.txt"
find /Library/Logs/DiagnosticReports "/Users/$U/Library/Logs/DiagnosticReports" -newermt "$START" \( -name "VTDecoder*" -o -name "irisxe-vtdecode*" -o -name "*panic*" \) -exec cp {} "$OUT/" \; 2>/dev/null
cat "$OUT/accel-properties.txt"
chown -R "$U" "$OUT"; zip -qr "$OUT.zip" "$OUT" && chown "$U" "$OUT.zip"
echo
echo "== done: send $OUT.zip (in $(pwd))"
