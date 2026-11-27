#!/usr/bin/env bash
# Tests an owncast snap on a disposable Ubuntu machine. Run as root.
#
#   smoke-test.sh <file.snap | channel:candidate> [report.md]
#
# Every check runs (one failure doesn't stop the rest) and the results go to
# report.md as a Markdown table, with the log of each failed check. Exits 1
# if any check failed.
#
# Environment:
#   UPSTREAM_TESTS=1  also run Owncast's own API test suite
#                     (test/automated/api at the snap's version tag)
#   UPGRADE_FROM=stable  also install that channel first, change settings,
#                     refresh to the snap under test, and check they survive
#                     (skipped when the channel is empty)
#
# Needs curl, ffmpeg, git, python3, and node/npm for UPSTREAM_TESTS.
# Removes any installed owncast snap first, and at the end.
set -uo pipefail

target="$1"
report="$(realpath -m "${2:-smoke-report.md}")"
name=owncast
data=/var/snap/$name/common/data
url=http://localhost:8080
work="$(mktemp -d)"
results=()
failed=0
streams=()

cleanup() {
  for pid in "${streams[@]}"; do kill "$pid" 2>/dev/null; done
  pkill -x ffmpeg 2>/dev/null
  snap remove --purge $name >/dev/null 2>&1
  rm -rf "$work"
}
trap cleanup EXIT

# --- helpers ----------------------------------------------------------------

wait_http() {  # url [seconds]
  for _ in $(seq "${2:-60}"); do
    curl -fsS -o /dev/null --max-time 5 "$1" 2>/dev/null && return 0
    sleep 1
  done
  echo "no answer from $1"
  return 1
}

install_target() {  # fresh install of the snap under test
  snap remove --purge $name >/dev/null 2>&1
  if [[ "$target" == channel:* ]]; then
    snap install $name --channel "${target#channel:}"
  else
    snap install --dangerous "$target"
  fi || return 1
  wait_http $url/api/status
}

start_stream() {  # key [seconds]
  timeout "${2:-600}" ffmpeg -hide_banner -loglevel error -nostdin -re \
    -f lavfi -i testsrc=size=640x360:rate=30 -f lavfi -i sine=frequency=440 \
    -c:v libx264 -preset veryfast -b:v 800k -g 60 -c:a aac \
    -f flv "rtmp://localhost:1935/live/$1" >/dev/null 2>&1 &
  streams+=($!)
}

stop_streams() {
  for pid in "${streams[@]}"; do kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; done
  streams=()
  pkill -x ffmpeg 2>/dev/null  # ocTestStream.sh's child
  sleep 2
}

wait_online() {  # seconds
  for _ in $(seq "${1:-40}"); do
    grep -q '"online":true' <<<"$(curl -fsS $url/api/status)" \
      && grep -q '\.ts$' <<<"$(curl -fsS $url/hls/0/stream.m3u8 2>/dev/null)" \
      && return 0
    sleep 1
  done
  echo "stream not online with HLS segments; /api/status: $(curl -s $url/api/status)"
  return 1
}

admin() {  # method path [json]
  curl -fsS -u admin:abc123 -X "$1" -H 'Content-Type: application/json' \
    ${3:+-d "$3"} "$url/api/admin/$2"
}

# systemd refuses a 6th start within 10 s (StartLimitBurst), so keep
# restart-causing commands (snap restart/set/unset/connect) ~3 s apart.
settle() { sleep 3; }

server_name() {
  curl -fsS $url/api/config | python3 -c 'import json,sys; print(json.load(sys.stdin)["name"])'
}

# check "description" function: runs it, records pass/fail and keeps its log.
check() {
  local desc="$1" log="$work/log-${#results[@]}"
  shift
  echo "== $desc"
  if "$@" >"$log" 2>&1; then
    results+=("| ✅ | $desc |")
  else
    results+=("| ❌ | $desc |")
    failed=$((failed + 1))
    {
      echo "<details><summary>❌ $desc</summary>"
      echo
      echo '```'
      tail -n 40 "$log"
      echo '--- snap logs ---'
      snap logs $name -n 25 2>&1
      echo '```'
      echo "</details>"
      echo
    } >>"$work/failures.md"
    sed 's/^/    /' "$log" | tail -n 20
  fi
}

# --- checks -----------------------------------------------------------------

t_install() {
  install_target || return 1
  grep -q ' active' <<<"$(snap services $name)" || { snap services $name; return 1; }
}

t_gpu_provider() {
  # default-provider pulls in mesa-2404 and auto-connects it; ffmpeg's
  # VA-API/VDPAU libraries come from there.
  grep -q 'mesa-2404:gpu-2404' <<<"$(snap connections $name)" || { snap connections $name; return 1; }
  # Owncast's own encoder list (it runs `ffmpeg -encoders` inside the
  # service), so this shows what users get in the admin page's codec menu.
  # No `snap run --shell` here: a confined root shell started by the test
  # tripped dac_override/dac_read_search denials on CI runners.
  admin GET serverconfig >"$work/serverconfig.json" || return 1
  python3 -c 'import json,sys; print("\n".join(json.load(open(sys.argv[1]))["supportedCodecs"]))' \
    "$work/serverconfig.json" >"$work/encoders.txt" || { cat "$work/serverconfig.json"; return 1; }
  local encoders="libx264 h264_vaapi"
  [[ "$(dpkg --print-architecture)" == amd64 ]] && encoders+=" h264_nvenc h264_qsv"
  for enc in $encoders; do
    grep -qx "$enc" "$work/encoders.txt" || { echo "no $enc encoder; Owncast lists:"; cat "$work/encoders.txt"; return 1; }
  done
}

t_web_and_admin() {
  local page
  page="$(curl -fsS $url/)" || return 1
  grep -qi owncast <<<"$page" || { echo "viewer page doesn't look like Owncast"; return 1; }
  local code
  code="$(curl -s -o /dev/null -w '%{http_code}' $url/api/admin/status)"
  [[ "$code" == 401 ]] || { echo "admin API without login: $code (expected 401)"; return 1; }
  grep -q '"versionNumber"' <<<"$(admin GET status)" || { echo "admin login with the default password failed"; return 1; }
}

t_stream() {
  start_stream abc123
  wait_online 45
  local rc=$?
  stop_streams
  return $rc
}

t_wrong_key() {
  start_stream not-the-key 20
  sleep 12
  local status
  status="$(curl -fsS $url/api/status)"
  stop_streams
  grep -q '"online":false' <<<"$status" || { echo "a wrong stream key went online: $status"; return 1; }
}

t_data_location() {
  for f in owncast.db logs/owncast.log; do
    [[ -e "$data/$f" ]] || { echo "missing $data/$f"; ls -la "$data"; return 1; }
  done
}

t_restart_keeps_config() {
  admin POST config/name '{"value":"Snap restart test"}' >/dev/null || return 1
  settle
  snap restart $name
  sleep 3
  wait_http $url/api/status || return 1
  [[ "$(server_name)" == "Snap restart test" ]] || { echo "name after restart: $(server_name)"; return 1; }
}

t_snap_set() {
  settle
  snap set $name webserver-port=8081
  wait_http http://localhost:8081/api/status || return 1
  for bad in webserver-port=99999 webserver-port=abc rtmp-port=0 webserver-ip=not-an-ip; do
    if snap set $name "$bad" 2>/dev/null; then echo "configure hook accepted $bad"; return 1; fi
  done
  settle
  snap set $name webserver-port=8080
  wait_http $url/api/status || return 1
  settle
  snap unset $name webserver-port
}

t_gpu_disconnected() {
  # Without the provider the service must still start and say how to fix it.
  settle
  snap disconnect $name:gpu-2404
  snap restart $name
  sleep 3
  local rc=0
  wait_http $url/api/status || rc=1
  local logs
  logs="$(snap logs $name -n 30)"
  grep -q "gpu-2404 interface isn't connected" <<<"$logs" || { echo "no hint in the log"; rc=1; }
  settle
  snap connect $name:gpu-2404 mesa-2404
  settle
  snap restart $name
  sleep 3
  wait_http $url/api/status || rc=1
  return $rc
}

t_upgrade() {
  local from="$UPGRADE_FROM"
  snap remove --purge $name >/dev/null 2>&1
  snap install $name --channel "$from" || return 1
  wait_http $url/api/status || return 1
  echo "from: $(snap list $name | tail -1)"
  admin POST config/name '{"value":"Snap upgrade test"}' >/dev/null || return 1
  snap set $name rtmp-port=1935
  if [[ "$target" == channel:* ]]; then
    snap refresh $name --channel "${target#channel:}" || return 1
  else
    snap install --dangerous "$target" || return 1
  fi
  echo "to: $(snap list $name | tail -1)"
  sleep 3
  wait_http $url/api/status || return 1
  [[ "$(server_name)" == "Snap upgrade test" ]] || { echo "name after upgrade: $(server_name)"; return 1; }
  [[ "$(snap get $name rtmp-port)" == 1935 ]] || { echo "snap option lost"; return 1; }
  start_stream abc123
  wait_online 45
  local rc=$?
  stop_streams
  return $rc
}

t_upstream_api() {
  # Owncast's own API suite, from the release this snap was built from, run
  # against a fresh install with a live stream (as upstream's run.sh does).
  install_target || return 1
  local version src="$work/upstream"
  version="$(snap list $name | awk 'NR==2 {print $2}')"
  git clone -q --depth 1 --branch "v$version" --filter=blob:none --sparse \
    https://github.com/owncast/owncast.git "$src" || return 1
  git -C "$src" sparse-checkout set test || return 1
  # 002_publicstatic writes into <repo>/data/public.
  ln -sfn "$data" "$src/data"
  # Upstream's own test stream: 009_configmanagement checks its exact format.
  (cd "$src/test" && exec timeout 900 ./ocTestStream.sh >/dev/null 2>&1) &
  streams+=($!)
  wait_online 45 || return 1
  (cd "$src/test/automated/api" && npm install --quiet --no-progress >/dev/null 2>&1) || { echo "npm install failed"; return 1; }
  (cd "$src/test/automated/api" && npx jest --json --outputFile="$work/jest.json" ./*.test.js) >"$work/jest.log" 2>&1
  local rc=$?
  stop_streams
  python3 - "$work/jest.json" "$work/upstream-count" <<'PY'
import json, sys
r = json.load(open(sys.argv[1]))
open(sys.argv[2], "w").write(f"{r['numPassedTests']}/{r['numTotalTests']}")
print(f"{r['numPassedTests']} passed, {r['numFailedTests']} failed, {r['numTotalTests']} total")
for suite in r["testResults"]:
    for t in suite["assertionResults"]:
        if t["status"] == "failed":
            print(f"FAILED {suite['name'].rsplit('/', 1)[-1]}: {t['fullName']}")
            print("  " + "\n  ".join(t["failureMessages"][0].splitlines()[:6]))
PY
  return $rc
}

t_apparmor() {
  # Known and harmless:
  # - /sys/kernel/mm/hugepages: the Go runtime's probe at startup
  # - /proc/<pid>/net/netstat: Owncast's network metrics (gopsutil); reading
  #   it needs network-observe (manual connect), and Owncast runs fine without
  local denials
  denials="$(journalctl -k --since "-30 min" 2>/dev/null | grep 'apparmor="DENIED"' | grep "snap.$name" \
    | grep -v -e 'name="/sys/kernel/mm/hugepages/' -e 'name="/proc/[0-9]*/net/netstat"')"
  if [[ -n "$denials" ]]; then
    echo "$denials"
    return 1
  fi
  return 0
}

# --- run --------------------------------------------------------------------

snap wait system seed.loaded
check "installs and the service starts" t_install
check "GPU provider (mesa-2404) connected; ffmpeg has the hardware encoders" t_gpu_provider
check "viewer page; admin API needs the password" t_web_and_admin
check "RTMP stream is transcoded to HLS" t_stream
check "a wrong stream key is rejected" t_wrong_key
check "database and logs are in \$SNAP_COMMON" t_data_location
check "settings survive a service restart" t_restart_keeps_config
check "snap set ports work; bad values are rejected" t_snap_set
check "service still starts without the GPU provider" t_gpu_disconnected
if [[ -n "${UPGRADE_FROM:-}" ]]; then
  channels="$(snap info $name)"
  if grep -qE "^  latest/${UPGRADE_FROM}: +[0-9]" <<<"$channels"; then
    check "upgrade from $UPGRADE_FROM keeps settings and streams" t_upgrade
  else
    results+=("| ➖ | upgrade from $UPGRADE_FROM (nothing on $UPGRADE_FROM yet) |")
  fi
fi
if [[ "${UPSTREAM_TESTS:-}" == 1 ]]; then
  check "Owncast's API test suite (test/automated/api)" t_upstream_api
fi
check "no unexpected AppArmor denials" t_apparmor

{
  echo "### $(dpkg --print-architecture): $( ((failed)) && echo "$failed check(s) failed" || echo "all checks passed")"
  echo
  [[ -s "$work/upstream-count" ]] && echo "Owncast API suite: $(cat "$work/upstream-count") tests passed" && echo
  echo "| | Check |"
  echo "| --- | --- |"
  printf '%s\n' "${results[@]}"
  echo
  [[ -f "$work/failures.md" ]] && cat "$work/failures.md"
} >"$report"
cat "$report"
((failed == 0))
