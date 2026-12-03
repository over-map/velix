#!/usr/bin/env bash
# Download one Geofabrik extract into cache/ (md5-checked; resumes when Geofabrik drops a long transfer, curl 18) and
# print its path. Skips the download when the cached copy matches the server's md5. Used by extract.sh and slice.py.
#
# Since ≈ 18 Nov 2026 every extract lives in its own folder and `…-latest.osm.pbf` redirects to a dated file
# (europe/luxembourg-latest.osm.pbf → europe/luxembourg/luxembourg-latest.osm.pbf → …/luxembourg-261118.osm.pbf);
# the .md5 exists only next to the dated file. So the URL is resolved first, and the checksum is compared by hash
# (its file name is the dated one). Old-layout URLs (the catalogue's) keep working through the redirects.
# Usage: bash stages/fetch_leaf.sh <url>
set -euo pipefail
cd /work/pipeline
URL="$1"; SRC="cache/$(basename "$URL")"; mkdir -p cache
# Geofabrik sometimes refuses a runner for a while (14 Nov: 30 min; 1–2 Dec: curl 7 for longer than the 16 min of tries
# then): ≈ 45 min of retries, then fail clearly (a build whose slice job failed downloads the leaf itself, from another
# runner).
retry() { local what="$1"; shift; for i in $(seq 1 18); do "$@" && return 0; [ "$i" = 18 ] || sleep $((i * 18)); done
          echo "[fetch] $what: Geofabrik unreachable" >&2; return 1; }
# The address and its checksum are fetched together: during Geofabrik's daily update `-latest` points to the new dated
# file a while before its .md5 exists (404s on 20 Nov, 15:35 UTC), so each try resolves again (≈ 20 min of tries).
# On 23 Nov the day's dated file stayed listed but missing (404 for > 5 h, file and .md5 both): when the dated file
# `-latest` points to can't be read (its address is still followed: no -f), the extract of one of the 3 days before
# is used (a day older is fine for a pack). Probes stop after 60 s: some requests hung after connecting.
served() { curl -fsS --connect-timeout 30 --max-time 60 -r 0-0 -o /dev/null "$1" && curl -fsSL --connect-timeout 30 --max-time 60 -o "$SRC.md5.new" "$1.md5"; }
resolve_md5() {
  local latest day cand
  latest=$(curl -sSIL --connect-timeout 30 --max-time 60 -o /dev/null -w '%{url_effective}' "$URL") && [ -n "$latest" ] || return 1
  served "$latest" && { FINAL="$latest"; return 0; }
  [[ "$latest" =~ -([0-9]{6})\.osm\.pbf$ ]] || return 1
  day="${BASH_REMATCH[1]}"
  for back in 1 2 3; do
    cand="${latest%-*.osm.pbf}-$(date -u -d "20${day:0:2}-${day:2:2}-${day:4:2} -$back day" +%y%m%d).osm.pbf"
    served "$cand" && { echo "[fetch] $latest missing: using $cand" >&2; FINAL="$cand"; return 0; }
  done
  return 1
}
# Geofabrik's servers disagreed for a while after its Nov 2026 move (two .md5 answers for one file a minute apart): on a
# mismatch, start over (address, checksum, file) up to 4 times before failing.
for round in 1 2 3 4; do
  retry "$URL" resolve_md5
  WANT=$(cut -d' ' -f1 "$SRC.md5.new"); rm -f "$SRC.md5.new"
  [[ "$WANT" =~ ^[0-9a-f]{32}$ ]] || { echo "[fetch] $FINAL.md5: not an md5" >&2; exit 1; }
  if [ -f "$SRC" ] && [ "$(cat "$SRC.md5" 2>/dev/null)" = "$WANT" ]; then
    [ "$(md5sum "$SRC" | cut -d' ' -f1)" = "$WANT" ] && { echo "$SRC"; exit 0; }
    rm -f "$SRC" "$SRC.md5"; echo "[fetch] $SRC: cached copy corrupt, downloading again" >&2
  fi
  echo "[fetch] downloading $FINAL" >&2
  # The partial file is named after the dated file, so a resume never mixes two days' extracts.
  PART="cache/$(basename "$FINAL").part"
  OK=""
  for i in $(seq 1 20); do
    curl -fsSL --connect-timeout 30 --speed-limit 10000 --speed-time 120 -C - -o "$PART" "$FINAL" && { OK=1; break; }
    echo "[fetch] resuming ($i)" >&2; sleep $((i * 5))
  done
  [ -n "$OK" ] || { echo "[fetch] $FINAL: download failed" >&2; exit 1; }
  if [ "$(md5sum "$PART" | cut -d' ' -f1)" = "$WANT" ]; then
    mv "$PART" "$SRC"; echo "$WANT" > "$SRC.md5"; echo "$SRC"; exit 0
  fi
  rm -f "$PART"; echo "[fetch] $FINAL: md5 mismatch (round $round), starting over" >&2; sleep $((round * 30))
done
echo "[fetch] $URL: md5 never matched" >&2; exit 1
