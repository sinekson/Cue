#!/bin/bash
# Finds the Apple TV's Log server on this Mac's network (port 8123, any
# address but the Mac's own, which is the simulator) and saves its log.
# Claude's sandbox can't reach the LAN: Claude runs this in the user's
# Terminal panel (run_in_terminal), then reads the file.
#
#   scripts/tv-log.sh                       # → /tmp/cue-tv.log, today
#   scripts/tv-log.sh ~/tv.log 2            # a path, the last 2 days
#   scripts/tv-log.sh ~/tv.log 1 192.168.0.85   # skip the scan
out="${1:-/tmp/cue-tv.log}"
days="${2:-1}"
found="${3:-}"
if [ -z "$found" ]; then
  me=$(ipconfig getifaddr en0 || ipconfig getifaddr en1)
  base=${me%.*}
  hits=$(mktemp)
  for i in $(seq 1 254); do
    ip="$base.$i"; [ "$ip" = "$me" ] && continue
    ( curl -s -m 1 -o /dev/null -w "%{http_code}" "$ip:8123/health" | grep -q 200 && echo "$ip" >> "$hits" ) &
  done
  wait
  found=$(head -1 "$hits"); rm -f "$hits"
  [ -z "$found" ] && { echo "No Log server on $base.x (Cue open on the TV?)"; exit 1; }
fi
echo "TV at $found"
curl -s -m 60 "$found:8123/log?days=$days" > "$out" && wc -l "$out"
