#!/bin/zsh
# [mac] Build the Mac app (Mac Catalyst) and optionally open it. Usage: scripts/build-mac.sh [build|run] [Debug|Release]
# Uses ./build/dd-mac as derived data (./build/dd-mac-original for HQ_IDENTITY=original: both apps are "HQ.app").
# Signs with the team's development certificate and a Mac Catalyst development profile, which the Keychain needs
# (-allowProvisioningUpdates with the App Store Connect key in ~/.appstoreconnect/dispatch.env, as ship.py, lets Xcode
# make it). The app lands in $DD/Build/Products/<config>-maccatalyst/HQ.app (the iPhone build stays
# HermesHQNative.app).
# HQ_IDENTITY=original builds the Hermes HQ record's app, as scripts/build.sh.
# `run` in Debug passes HQN_SIGNIN_URL / HQN_SIGNIN_USERNAME / HQN_SIGNIN_PASSWORD through from this shell, so a signed-out
# app signs in to a fixture by itself (SignInService.debugSignInFromEnvironment).
set -e
cd "$(dirname "$0")/.."
# [duo] Xcode 27.2 as scripts/ship.py (the Duo's sensor column); DEVELOPER_DIR set by the caller wins.
[[ -z $DEVELOPER_DIR && -d /Applications/Xcode-27.2.app ]] && export DEVELOPER_DIR=/Applications/Xcode-27.2.app/Contents/Developer
ACTION=${1:-build}; CONFIG=${2:-Debug}
[[ ${HQ_IDENTITY:-native} == original ]] && export HQ_ORIGINAL=YES || unset HQ_ORIGINAL
DD=build/dd-mac${HQ_ORIGINAL:+-original}
ENT_TMP=""
trap 'rm -f "$ENT_TMP"' EXIT
xcodegen generate -q
RESOLVED_FLAGS=()
if [[ -f Package.resolved ]]; then
  mkdir -p HermesHQNative.xcodeproj/project.xcworkspace/xcshareddata/swiftpm
  cp Package.resolved HermesHQNative.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
  RESOLVED_FLAGS=(-onlyUsePackageVersionsFromResolvedFile)
fi
mkdir -p build
AUTH=()
KEYS=()
ENVFILE=~/.appstoreconnect/dispatch.env
if [[ -r $ENVFILE ]]; then
  KEYS=("${(@f)$(python3 -c '
import pathlib, shlex, sys
values = {}
for line in pathlib.Path(sys.argv[1]).read_text().splitlines():
    line = line.strip().removeprefix("export ")
    if "=" in line and not line.startswith("#"):
        k, v = line.split("=", 1); parts = shlex.split(v, comments=True); values[k.strip()] = parts[0] if parts else ""
print(pathlib.Path(values["ASC_KEY_PATH"]).expanduser()); print(values["ASC_KEY_ID"]); print(values["ASC_ISSUER_ID"])' $ENVFILE)}")
  AUTH=(-authenticationKeyPath $KEYS[1] -authenticationKeyID $KEYS[2] -authenticationKeyIssuerID $KEYS[3])
fi
# Builds and test runs step behind everything else on this Mac (it also runs Hermes: on 2026-11-18 a test run here
# stalled the gateway for 25 minutes and both apps said they couldn't reach it). HQ_NICE=0 runs at full priority.
NICE=(nice -n ${HQ_NICE:-10}); [[ ${HQ_NICE:-10} == 0 ]] && NICE=()
set +e
$NICE xcodebuild -project HermesHQNative.xcodeproj -scheme HermesHQNative -configuration $CONFIG \
  -destination 'platform=macOS,variant=Mac Catalyst' -derivedDataPath $DD $RESOLVED_FLAGS -allowProvisioningUpdates $AUTH \
  build -quiet 2>&1 | HQ_REDACT_1="${KEYS[1]:-}" HQ_REDACT_2="${KEYS[2]:-}" HQ_REDACT_3="${KEYS[3]:-}" python3 -c '
import os, sys
secrets = sorted([os.environ.get(k, "") for k in ("HQ_REDACT_1", "HQ_REDACT_2", "HQ_REDACT_3") if os.environ.get(k)], key=len, reverse=True)
for line in sys.stdin:
    for s in secrets:
        line = line.replace(s, "[REDACTED]")
    sys.stdout.write(line)
' > build/last-mac-build.log
STATUS=${pipestatus[1]}
set -e
grep -v -E '^(note:|\s*$)|appintentsmetadataprocessor' build/last-mac-build.log | tail -80
echo "xcodebuild mac build exit $STATUS"
[[ $STATUS -eq 0 ]] || exit $STATUS
APP="$DD/Build/Products/$CONFIG-maccatalyst/HQ.app"
if [[ $CONFIG == Release ]]; then
  python3 scripts/optimize-mac-bundle.py "$APP"
  SIGN_ID=$(codesign -dvv "$APP" 2>&1 | sed -n 's/^Authority=\(.*\)$/\1/p' | head -1)
  if [[ -n $SIGN_ID ]]; then
    ENT_TMP=$(mktemp)
    codesign -d --entitlements :- "$APP" 2>/dev/null > "$ENT_TMP"
    [[ -d "$APP/Contents/Frameworks/WebRTC.framework" ]] && codesign --force --sign "$SIGN_ID" --options runtime --timestamp=none "$APP/Contents/Frameworks/WebRTC.framework"
    codesign --force --sign "$SIGN_ID" --options runtime --timestamp=none --entitlements "$ENT_TMP" "$APP"
    rm -f "$ENT_TMP"
    ENT_TMP=""
  fi
fi
echo "app: $APP"
if [[ $ACTION == run ]]; then
  { pkill -x 'HQ'; pkill -x 'Hermes HQ'; } 2>/dev/null && sleep 1 || true
  # Through Launch Services (not as this shell's child), so the app runs as it would from the Finder.
  ENVS=()
  for name in HQN_SIGNIN_URL HQN_SIGNIN_USERNAME HQN_SIGNIN_PASSWORD; do [[ -n ${(P)name} ]] && ENVS+=(--env "$name=${(P)name}"); done
  open -n $ENVS "$APP"
  echo "opened"
fi
