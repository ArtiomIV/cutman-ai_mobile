#!/bin/zsh
# T16.18.C, third round.
D=${CUTMAN_IPHONE_ID:?the phone, from: xcrun devicectl list devices}; B=com.artiomivanov.cutmanai.cameraprobe
R() { zsh ~/dev/probe-run.sh "$1" > /dev/null; if [ $? -ne 0 ]; then echo "FAILED $(date +%T) $1"; tail -4 /tmp/probe-launch.log; exit 1; fi; echo "done $(date +%T) $1"; }
R "-lens wide -fps 120 -stab off -seconds 600"
xcrun devicectl device process launch --terminate-existing --device $D $B > /dev/null 2>&1; echo "cooling $(date +%T)"; sleep 360
R "-lens wide -fps 60 -seconds 600"
R "-lens wide -fps 30 -stab cinematic -seconds 25"
R "-lens wide -fps 60 -stab cinematic -seconds 25"
R "-lens wide -fps 30 -stab cinematicExtended -seconds 25"
xcrun devicectl device process launch --terminate-existing --device $D $B > /dev/null 2>&1; echo "cooling $(date +%T)"; sleep 1
