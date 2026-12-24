#!/bin/zsh
# T16.18.C, second round.
D=${CUTMAN_IPHONE_ID:?the phone, from: xcrun devicectl list devices}; B=com.artiomivanov.cutmanai.cameraprobe
R() { zsh ~/dev/probe-run.sh "$1" > /dev/null; if [ $? -ne 0 ]; then echo "FAILED $(date +%T) $1"; tail -4 /tmp/probe-launch.log; exit 1; fi; echo "done $(date +%T) $1"; }
R "-lens wide -res hd1080 -fps 120 -stab off -seconds 600"
# Open without a job: camera off, screen on, so that the phone does not lock.
xcrun devicectl device process launch --terminate-existing --device $D $B > /dev/null 2>&1; echo "cooling $(date +%T)"; sleep 360
R "-lens wide -fps 120 -stab off -lut none -seconds 600"
R "-lens wide -res hd1080 -fps 60 -seconds 180"
R "-lens wide -fps 30 -iso 400 -seconds 30"
R "-lens wide -fps 30 -shutter 0.01 -seconds 30"
xcrun devicectl device process launch --terminate-existing --device $D $B > /dev/null 2>&1
