#!/bin/bash
# End-to-end check on a disposable macOS machine (CI runner with passwordless sudo):
# install the built daemon, drive it over its socket like the app does, check the Firefox and
# Chrome policies, tamper repair, real blocking in headless Chrome, and uninstall.
# Never run this on your own Mac: it installs and removes SiteLock system-wide.
set -euo pipefail
cd "$(dirname "$0")/.."

[[ "${CI:-}" == "true" ]] || { echo "e2e.sh only runs in CI (it changes system state)." >&2; exit 1; }

DAEMON=build/SiteLock.app/Contents/MacOS/sitelockd
PASSWORD=ci-password-1
FIREFOX_PLIST=/Library/Preferences/org.mozilla.firefox.plist
CHROME_PLIST="/Library/Managed Preferences/com.google.Chrome.plist"
CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
FIREFOX="/Applications/Firefox.app/Contents/MacOS/firefox"
EDGE_APP="/Applications/Microsoft Edge.app"
EDGE="$EDGE_APP/Contents/MacOS/Microsoft Edge"
EDGE_PLIST="/Library/Managed Preferences/com.microsoft.Edge.plist"
SITE=https://example.com

step() { echo; echo "== $*"; }
fail() { echo "FAIL: $*" >&2; exit 1; }
# On any failure, show what sitelockd logged.
trap 'status=$?; if (( status != 0 )); then echo "== sitelockd log"; sudo log show --last 10m --predicate "subsystem == \"local.sitelock\""; fi' EXIT

# One JSON request per connection, like the app.
request() {
  python3 - "$1" <<'EOF'
import json, socket, sys
s = socket.socket(socket.AF_UNIX)
s.settimeout(60)
s.connect("/var/run/sitelockd.sock")
s.sendall((sys.argv[1] + "\n").encode())
data = b""
while not data.endswith(b"\n"):
    chunk = s.recv(65536)
    if not chunk:
        break
    data += chunk
reply = json.loads(data)
print(json.dumps(reply))
sys.exit(0 if reply.get("ok") else 1)
EOF
}

# Prints the page Chrome (or the browser binary given) renders for $SITE (fresh profile each time).
chrome_page() {
  local bin=${1:-$CHROME} profile; profile=$(mktemp -d)
  "$bin" --headless=new --disable-gpu --no-first-run --no-default-browser-check \
    --user-data-dir="$profile" --virtual-time-budget=5000 --dump-dom "$SITE" 2>/dev/null || true
  rm -rf "$profile"
}

wait_for() { # seconds, command...
  local n=$1; shift
  for _ in $(seq 1 "$n"); do "$@" && return 0; sleep 1; done
  return 1
}

step "Baseline: Chrome loads $SITE"
[[ -x "$CHROME" ]] || fail "Google Chrome is not installed on this runner"
chrome_page | grep -q "Example Domain" || fail "baseline page did not load"
[[ -x "$EDGE" ]] || fail "Microsoft Edge is not installed on this runner"
chrome_page "$EDGE" | grep -q "Example Domain" || fail "baseline page did not load in Edge"

step "Install"
sudo "$DAEMON" install
sudo launchctl print system/local.sitelock.daemon >/dev/null || fail "LaunchDaemon not loaded"
test -x /Library/PrivilegedHelperTools/sitelockd || fail "helper not installed"

step "Set password, add example.com, enable Chrome"
request '{"command":"hello"}'
request "{\"command\":\"setup\",\"password\":\"$PASSWORD\"}"
request "{\"command\":\"add\",\"password\":\"$PASSWORD\",\"domain\":\"example.com\"}"
request "{\"command\":\"setBrowser\",\"password\":\"$PASSWORD\",\"browser\":\"com.google.Chrome\",\"enabled\":true}"
if request '{"command":"list","password":"wrong-password"}' >/dev/null; then fail "wrong password accepted"; fi

step "Policies written"
sudo plutil -p "$FIREFOX_PLIST"
sudo plutil -p "$FIREFOX_PLIST" | grep -q '\*://\*\.example\.com/\*' || fail "Firefox WebsiteFilter missing"
sudo plutil -p "$CHROME_PLIST"
sudo plutil -p "$CHROME_PLIST" | grep -q '"example.com"' || fail "Chrome URLBlocklist missing"

step "Tamper repair"
sudo rm -f "$CHROME_PLIST" "$FIREFOX_PLIST"
wait_for 10 sudo test -f "$CHROME_PLIST" || fail "Chrome policy not restored"
wait_for 10 sudo test -f "$FIREFOX_PLIST" || fail "Firefox policy not restored"
echo "both policy files restored"

step "Chrome blocks $SITE"
PAGE=$(chrome_page)
echo "$PAGE" | grep -o 'ERR_[A-Z_]*' | sort -u || true
if echo "$PAGE" | grep -q "Example Domain"; then
  fail "Chrome still loads $SITE: the Managed Preferences policy is not honoured"
fi
echo "blocked"

step "Running Chrome and Firefox: an unblock and its expiry restart them and reopen them"
LIVE_PROFILE=$(mktemp -d)
"$CHROME" --headless=new --disable-gpu --no-first-run --no-default-browser-check \
  --user-data-dir="$LIVE_PROFILE" about:blank >/dev/null 2>&1 &
wait_for 20 pgrep -x "Google Chrome" >/dev/null || fail "headless Chrome did not start"
[[ -x "$FIREFOX" ]] || fail "Firefox is not installed on this runner"
FX_PROFILE=$(mktemp -d)
# With a window, like a user's Firefox.
"$FIREFOX" --no-remote --profile "$FX_PROFILE" about:blank >/dev/null 2>&1 &
# Firefox notes every startup and shutdown step it reaches in sessionCheckpoints.json;
# only a clean quit reaches profile-before-change.
fx_reached() { grep -q "\"$1\"" "$FX_PROFILE/sessionCheckpoints.json" 2>/dev/null; }
wait_for 60 fx_reached sessionstore-windows-restored || fail "Firefox did not finish starting"
echo "console user: $(stat -f %Su /dev/console)"
chrome_reopened_since() { # the newest Chrome main process is not pid $1 (which was quit)
  local pid; pid=$(pgrep -nx "Google Chrome" || true)
  [[ -n "$pid" && "$pid" != "$1" ]]
}
reopen_logged() { # sitelockd logged that it reopened the browser named $1
  sudo log show --last 5m --predicate 'subsystem == "local.sitelock"' | grep "reopened $1" >/dev/null
}
quit_request_logged() { # sitelockd logged that it asked the browser named $1 to quit
  sudo log show --last 5m --predicate 'subsystem == "local.sitelock"' | grep -E "asked .*$1.* to quit" >/dev/null
}
BEFORE=$(pgrep -nx "Google Chrome")
REPLY=$(request "{\"command\":\"unblock\",\"password\":\"$PASSWORD\",\"domain\":\"example.com\",\"minutes\":1}")
echo "$REPLY"
echo "$REPLY" | grep -q '"quitBrowsers": \["com.google.Chrome", "org.mozilla.firefox"\]' || fail "the unblock did not quit Chrome and Firefox"
if ! fx_reached profile-before-change; then
  cat "$FX_PROFILE/sessionCheckpoints.json" || true
  fail "Firefox was killed instead of quitting: its profile records no clean shutdown"
fi
echo "Firefox quit cleanly"
wait_for 20 quit_request_logged "Firefox" || fail "sitelockd did not log asking Firefox to quit"
wait_for 20 chrome_reopened_since "$BEFORE" || fail "Chrome was not reopened after the unblock"
wait_for 20 reopen_logged "Google Chrome" || fail "sitelockd did not log reopening Chrome within 20 s"
wait_for 20 reopen_logged "Firefox" || fail "sitelockd did not log reopening Firefox within 20 s"
sleep 1
if pgrep -lx open; then fail "a stuck open process was left behind"; fi
REOPENED=$(pgrep -nx "Google Chrome")
echo "quit and reopened for the unblock"
wait_for 90 chrome_reopened_since "$REOPENED" || fail "Chrome was not restarted and reopened when the unblock expired"
echo "quit and reopened when the unblock expired"
# What sitelockd logged about both restarts: who was asked to quit and how long that took, who needed SIGTERM.
sudo log show --last 5m --predicate 'subsystem == "local.sitelock"' | grep -E '\] (asked|quit|reopen)|applying new list|timed out' \
  | sed -E 's/^([0-9-]+ [0-9:.]+).*sitelockd\] /\1 /' || true
pkill -x "Google Chrome" || true
pkill -x firefox || true
rm -rf "$LIVE_PROFILE" "$FX_PROFILE"

step "Edge: found by its app id, restarted and reopened when turned on, blocks $SITE"
EDGE_ID=$(defaults read "$EDGE_APP/Contents/Info" CFBundleIdentifier)
echo "Edge app id: $EDGE_ID"
[[ "$EDGE_ID" == "com.microsoft.edgemac" ]] || fail "Edge's app id is $EDGE_ID, not com.microsoft.edgemac"
EDGE_PROFILE=$(mktemp -d)
"$EDGE" --headless=new --disable-gpu --no-first-run --no-default-browser-check \
  --user-data-dir="$EDGE_PROFILE" about:blank >/dev/null 2>&1 &
wait_for 20 pgrep -x "Microsoft Edge" >/dev/null || fail "headless Edge did not start"
REPLY=$(request "{\"command\":\"setBrowser\",\"password\":\"$PASSWORD\",\"browser\":\"com.microsoft.Edge\",\"enabled\":true}")
echo "$REPLY"
echo "$REPLY" | grep -q '"quitBrowsers": \["com.microsoft.Edge"' || fail "turning Edge on did not quit it"
wait_for 20 reopen_logged "Microsoft Edge" || fail "sitelockd did not reopen Edge within 20 s"
pkill -x "Microsoft Edge" || true
rm -rf "$EDGE_PROFILE"
sudo plutil -p "$EDGE_PLIST" | grep -q '"example.com"' || fail "Edge URLBlocklist missing"
PAGE=$(chrome_page "$EDGE")
echo "$PAGE" | grep -o 'ERR_[A-Z_]*' | sort -u || true
if echo "$PAGE" | grep -q "Example Domain"; then fail "Edge still loads $SITE"; fi
echo "blocked"

site_reachable() { curl -s --max-time 10 -o /dev/null "$SITE"; }
hosts_block_has() { # SiteLock block in /etc/hosts contains the given line
  sed -n '/^# BEGIN SiteLock/,/^# END SiteLock/p' /etc/hosts | grep -qxF "$1"
}

step "Safari: /etc/hosts block"
request "{\"command\":\"setBrowser\",\"password\":\"$PASSWORD\",\"browser\":\"com.apple.Safari\",\"enabled\":true}"
grep -A100 '^# BEGIN SiteLock' /etc/hosts
hosts_block_has "0.0.0.0 example.com" || fail "/etc/hosts lacks 0.0.0.0 example.com"
hosts_block_has "0.0.0.0 www.example.com" || fail "/etc/hosts lacks 0.0.0.0 www.example.com"
if site_reachable; then fail "curl still reaches $SITE with the hosts block in place"; fi
echo "blocked"

step "Safari: hosts tamper repair"
sudo sed -i '' '/example\.com/d' /etc/hosts
! hosts_block_has "0.0.0.0 example.com" || fail "test could not remove the block lines"
wait_for 10 hosts_block_has "0.0.0.0 example.com" || fail "/etc/hosts block not restored"
echo "block restored"

step "Safari off removes the block"
request "{\"command\":\"setBrowser\",\"password\":\"$PASSWORD\",\"browser\":\"com.apple.Safari\",\"enabled\":false}"
! grep -q 'BEGIN SiteLock' /etc/hosts || fail "/etc/hosts block left after disabling Safari"
site_reachable || fail "curl cannot reach $SITE after disabling Safari"
echo "unblocked"
request "{\"command\":\"setBrowser\",\"password\":\"$PASSWORD\",\"browser\":\"com.apple.Safari\",\"enabled\":true}"
wait_for 10 hosts_block_has "0.0.0.0 example.com" || fail "/etc/hosts block not written on re-enable"

step "Free unblocks work without the password, once a week here"
chrome_blocks() { sudo plutil -p "$CHROME_PLIST" 2>/dev/null | grep -q "\"$1\""; }
request "{\"command\":\"setAllowance\",\"password\":\"$PASSWORD\",\"domain\":\"example.com\",\"count\":1,\"minutes\":5}" >/dev/null
request '{"command":"status"}' | grep -q '"example.com": {"left": 1, "maxMinutes": 5, "perWeek": 1}' || fail "status does not offer the free unblock"
if request '{"command":"freeUnblock","domain":"example.com","minutes":6}'; then fail "a free unblock over the limit was accepted"; fi
request '{"command":"freeUnblock","domain":"example.com","minutes":1}' || fail "the free unblock was refused"
if chrome_blocks example.com; then fail "Chrome still blocks example.com during the free unblock"; fi
request '{"command":"reblockNow","domain":"example.com"}' >/dev/null
chrome_blocks example.com || fail "example.com not blocked again after Re-block now"
if request '{"command":"freeUnblock","domain":"example.com","minutes":1}'; then fail "a used-up free unblock was accepted"; fi
echo "one free unblock used, the second refused"

step "Profiles: only the active profile's list is blocked"
REPLY=$(request "{\"command\":\"saveProfile\",\"password\":\"$PASSWORD\",\"name\":\"Holidays\",\"details\":\"\",\"color\":\"green\"}")
HOLIDAYS=$(echo "$REPLY" | python3 -c 'import json, sys; print(next(p["id"] for p in json.load(sys.stdin)["state"]["profiles"] if p["name"] == "Holidays"))')
request "{\"command\":\"add\",\"password\":\"$PASSWORD\",\"domain\":\"example.org\",\"profile\":\"$HOLIDAYS\"}" >/dev/null
if chrome_blocks example.org; then fail "a site of an inactive profile is blocked"; fi
request "{\"command\":\"activateProfile\",\"password\":\"$PASSWORD\",\"profile\":\"$HOLIDAYS\"}" >/dev/null
chrome_blocks example.org || fail "the activated profile's site is not blocked"
if chrome_blocks example.com; then fail "a site of the previous profile is still blocked"; fi
request "{\"command\":\"activateProfile\",\"password\":\"$PASSWORD\",\"profile\":\"default\"}" >/dev/null
chrome_blocks example.com || fail "switching back did not block example.com"
echo "profiles switch the blocked list"

step "Uninstall needs the password"
if printf 'wrong-password\n' | sudo "$DAEMON" uninstall; then fail "uninstall accepted a wrong password"; fi
printf '%s\n' "$PASSWORD" | sudo "$DAEMON" uninstall
! sudo launchctl print system/local.sitelock.daemon >/dev/null 2>&1 || fail "LaunchDaemon still loaded"
for f in /Library/PrivilegedHelperTools/sitelockd /Library/LaunchDaemons/local.sitelock.daemon.plist \
         "/Library/Application Support/SiteLock" "$CHROME_PLIST" "$EDGE_PLIST"; do
  if sudo test -e "$f"; then fail "$f left behind"; fi
done
! sudo plutil -p "$FIREFOX_PLIST" 2>/dev/null | grep -q WebsiteFilter || fail "Firefox policy left behind"

! grep -q 'BEGIN SiteLock' /etc/hosts || fail "/etc/hosts block left behind"

step "Chrome loads $SITE again"
chrome_page | grep -q "Example Domain" || fail "page still blocked after uninstall"
chrome_page "$EDGE" | grep -q "Example Domain" || fail "page still blocked in Edge after uninstall"

echo; echo "e2e passed"
