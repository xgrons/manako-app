#!/bin/zsh
# Keep Manako installed with a free Apple ID: when the 7-day profile is close to expiry, get a fresh one,
# rebuild and reinstall over Wi-Fi (same bundle ID → library and settings are kept).
# Run by launchd every 6 h (Tools/com.manako.resign.plist); FORCE=1 renews now.
set -u
ROOT="${0:A:h:h}"
# Device and app ID from Config/Local.xcconfig (MANAKO_UDID, MANAKO_BUNDLE_ID), or the environment.
local_setting() { grep -E "^$1 *=" "$ROOT/Config/Local.xcconfig" 2>/dev/null | sed -E 's/^[^=]*= *//' | tr -d ' '; }
UDID="${MANAKO_UDID:-$(local_setting MANAKO_UDID)}"
BUNDLE="${MANAKO_BUNDLE_ID:-$(local_setting MANAKO_BUNDLE_ID)}"
[[ -n "$UDID" && -n "$BUNDLE" ]] || { print "Set MANAKO_UDID and MANAKO_BUNDLE_ID in Config/Local.xcconfig"; exit 1; }
MIN_DAYS="${MIN_DAYS:-2.5}"
APP="$ROOT/build-device/Build/Products/Debug-iphoneos/Manako.app"
PROFILES="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin"
log() { print -r -- "$(date '+%F %T') $*"; }

expiry() { security cms -D -i "$1" 2>/dev/null | plutil -extract ExpirationDate raw -o - - 2>/dev/null; }
days_left() {
  local e; e=$(expiry "$APP/embedded.mobileprovision") || { echo 0; return; }
  echo $(( ( $(date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$e" +%s) - $(date +%s) ) / 86400.0 ))
}

left=$(days_left)
if [[ "${FORCE:-0}" != 1 ]] && (( left > MIN_DAYS )); then log "ok: ${left} days left"; exit 0; fi

xcrun devicectl list devices 2>/dev/null | grep "$UDID" | grep -q "available" || { log "iPhone not reachable (same Wi-Fi?) — will retry"; exit 0; }
log "renewing (${left} days left)"

# Drop the old profile(s) for this app so Xcode fetches a new 7-day one.
for p in "$PROFILES"/*.mobileprovision(N); do
  security cms -D -i "$p" 2>/dev/null | plutil -extract Entitlements.application-identifier raw -o - - 2>/dev/null | grep -q "\.$BUNDLE$" && rm -f "$p" && log "removed old profile ${p:t}"
done
rm -rf "$APP"
cd "$ROOT" || exit 1
command -v xcodegen >/dev/null && xcodegen generate --quiet >/dev/null 2>&1   # project is generated from project.yml
out=$(xcodebuild -project Manako.xcodeproj -scheme Manako -destination "id=$UDID" -allowProvisioningUpdates \
      -derivedDataPath build-device build 2>&1)
if ! print -r -- "$out" | grep -q "BUILD SUCCEEDED"; then log "build failed:"; print -r -- "$out" | grep -E "error:" | head -5; exit 1; fi
if xcrun devicectl device install app --device "$UDID" "$APP" >/dev/null 2>&1; then
  log "installed; profile now expires $(expiry "$APP/embedded.mobileprovision")"
else
  log "install failed — iPhone locked or off Wi-Fi? will retry"; exit 1
fi
