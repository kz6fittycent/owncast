#!/usr/bin/env bash
# Headless check of a built owncast snap: installs it, then checks the web UI,
# the admin API, an RTMP stream turning into HLS, and the port settings.
# Usage: sudo .github/scripts/smoke-test.sh owncast_<version>_<arch>.snap
# Needs ffmpeg and curl on the machine. Removes any installed owncast snap first.
set -euo pipefail

snap_file="$1"
fail() { echo "::error::$*"; snap logs owncast -n 50 || true; exit 1; }

wait_http() {  # url, seconds
  for _ in $(seq "$2"); do
    curl -fsS -o /dev/null "$1" 2>/dev/null && return 0
    sleep 1
  done
  return 1
}

snap remove --purge owncast >/dev/null 2>&1 || true
snap install --dangerous "$snap_file"

echo "== web UI"
wait_http http://localhost:8080/ 60 || fail "web UI never answered on :8080"
code="$(curl -s -o /dev/null -w '%{http_code}' http://localhost:8080/api/admin/status)"
[[ "$code" == 401 ]] || fail "admin API without login returned $code, expected 401"
curl -fsS -u admin:abc123 http://localhost:8080/api/admin/status | grep -q '"versionNumber"' \
  || fail "admin API login with the default password failed"

echo "== RTMP stream -> HLS"
timeout 45 ffmpeg -hide_banner -loglevel error -re \
  -f lavfi -i testsrc=size=640x360:rate=30 -f lavfi -i sine=frequency=440 \
  -c:v libx264 -preset veryfast -b:v 800k -g 60 -c:a aac \
  -f flv rtmp://localhost:1935/live/abc123 2>/dev/null &
ff=$!
online=false
for _ in $(seq 40); do
  if curl -fsS http://localhost:8080/api/status | grep -q '"online":true' \
     && curl -fsS http://localhost:8080/hls/0/stream.m3u8 2>/dev/null | grep -q '\.ts$'; then
    online=true
    break
  fi
  sleep 1
done
kill "$ff" 2>/dev/null || true
wait "$ff" 2>/dev/null || true
[[ "$online" == true ]] || fail "stream never went online with HLS segments (is ffmpeg in the snap working?)"
data=/var/snap/owncast/common/data
[[ -f "$data/owncast.db" ]] || fail "no database in $data"

echo "== snap set webserver-port"
snap set owncast webserver-port=8081
wait_http http://localhost:8081/ 60 || fail "web UI not on :8081 after snap set webserver-port=8081"
if snap set owncast webserver-port=99999 2>/dev/null; then
  fail "configure hook accepted an invalid port"
fi
snap set owncast webserver-port=8080
wait_http http://localhost:8080/ 60 || fail "web UI not back on :8080"
snap unset owncast webserver-port

echo "== AppArmor denials"
if journalctl -k --since "-10 min" 2>/dev/null | grep 'apparmor="DENIED"' | grep 'snap.owncast'; then
  echo "::warning::AppArmor denials above (not fatal)"
fi

snap remove --purge owncast
echo "Smoke test passed."
