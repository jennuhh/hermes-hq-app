#!/bin/zsh
# Pictures of the OpenClaw tool and settings pages in both looks, one launch a picture.
#   scripts/openclaw-look-shots.sh <outdir> [page…]
# With no page named, every page. A page is the route id without "openclaw:" (models, skills, agent-files, usage,
# jobs, sessions … see App/Debug/OpenClawPageDebugHook.swift); "page@Tab name" opens it on that tab
# (devices@Devices, "jobs@Run history"; tabs inside tabs split by commas).
# Each picture is <outdir>/<page>[-<tab>]--<variant>.png, for the variants
#   oc-dark        OpenClaw side, the look on, skin oc-claw, dark
#   native-dark    the look off, dark
#   native-light   the look off, light
# It signs the app in to the stand-in gateway (scripts/fixtures/openclaw-gateway.py --pages --side-chats: invented
# data only), which it starts on a port of its own and stops at the end.
#
# Environment:
#   HQ_OC_SIM       the simulator's udid (default: the one named "HQ OC Look"; it is booted if it is not)
#   HQ_OC_APP       the built app (default build/dd/Build/Products/Debug-iphonesimulator/HermesHQNative.app)
#   HQ_OC_VARIANTS  which variants, e.g. "oc-dark native-light" (default: all three)
#   HQ_OC_SKIN      the skin of oc-dark (default oc-claw)
#   HQ_OC_WAIT      the longest a page gets to load, seconds (default 14; a page whose reads have gone quiet is
#                   photographed sooner)
#   HQ_OC_URL, HQ_OC_TOKEN   another OpenClaw gateway instead of the stand-in. Its pictures hold whatever that
#                   gateway holds: keep them out of the repo.
#   HQ_OC_EXTRA     more launch arguments for every launch
#   HQ_OC_FIXTURE_ARGS  more arguments for the stand-in (e.g. "--chat-story --approval" for the chat pictures; pages
#                   "chat" and "chats" open otto's Main chat and the Chats tab; "side:<session key>" a side chat,
#                   e.g. side:agent:otto:hq-trip, pictured as side-agent-otto-hq-trip--<variant>.png)
#   HQ_OC_LOG       keep the stand-in's request log in this file: a "# page--variant" line, then each read that page
#                   made ("? " in front of one the stand-in has no answer for)
set -e
cd "$(dirname "$0")/.."
[[ -n $1 ]] || { echo "usage: $0 <outdir> [page…]" >&2; exit 2 }
OUT=$1; shift
PAGES=("$@")
(( $#PAGES )) || PAGES=(models search voice profile config secrets approvals questions devices about labs debug live
  activity dashboards usage jobs sessions skills skill-workshop plugins mcp channels dreaming memory memory-import
  workboard systems worktrees portals cloud-workers custodian meetings agent-files)
VARIANTS=(${=HQ_OC_VARIANTS:-oc-dark native-dark native-light})
APP=${HQ_OC_APP:-build/dd/Build/Products/Debug-iphonesimulator/HermesHQNative.app}
[[ -d $APP ]] || { echo "no app at $APP: run scripts/build.sh build <udid> first" >&2; exit 1 }
U=${HQ_OC_SIM:-$(xcrun simctl list devices | sed -n 's/^ *HQ OC Look (\([0-9A-F-]*\)).*/\1/p' | head -1)}
[[ -n $U ]] || { echo 'no simulator named "HQ OC Look": make one, or set HQ_OC_SIM' >&2; exit 1 }
BID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP/Info.plist")
mkdir -p "$OUT"

LOG=""; GATEWAY=""
if [[ -z $HQ_OC_URL ]]; then
  PORT=${HQ_OC_PORT:-9983}
  LOG=${HQ_OC_LOG:-$(mktemp -t openclaw-look-shots)}; : > "$LOG"
  python3 scripts/fixtures/openclaw-gateway.py --port $PORT --pages --side-chats ${=HQ_OC_FIXTURE_ARGS} --log "$LOG" >/dev/null 2>&1 &
  GATEWAY=$!
  trap 'kill $GATEWAY 2>/dev/null; [[ -n $HQ_OC_LOG ]] || rm -f "$LOG"' EXIT
  HQ_OC_URL=http://127.0.0.1:$PORT; HQ_OC_TOKEN=demo-token-123
  for i in {1..40}; do curl -fs $HQ_OC_URL/healthz >/dev/null 2>&1 && break; sleep 0.25; done
fi
export SIMCTL_CHILD_HQN_SIGNIN_URL=$HQ_OC_URL SIMCTL_CHILD_HQN_SIGNIN_OPENCLAW_TOKEN=$HQ_OC_TOKEN

xcrun simctl bootstatus $U -b >/dev/null
xcrun simctl terminate $U $BID >/dev/null 2>&1 || true
xcrun simctl install $U "$APP"
xcrun simctl status_bar $U override --time "9:41" --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3 >/dev/null 2>&1 || true

# Waits until the page's reads have gone quiet (the stand-in's log stops growing), HQ_OC_WAIT at most.
settle() {
  local most=${HQ_OC_WAIT:-14} last=-1 quiet=0 size
  sleep 4
  if [[ -z $LOG ]]; then sleep $(( most > 4 ? most - 4 : 0 )); return; fi
  for (( t = 4; t < most; t++ )); do
    size=$(stat -f %z "$LOG")
    if [[ $size == $last ]]; then (( ++quiet >= 2 )) && break; else quiet=0; fi
    last=$size; sleep 1
  done
  sleep 1.5
}

FAILED=()
for variant in $VARIANTS; do
  # Every variant sets the whole theme: the theme arguments write the stored theme, so nothing may be left over.
  case $variant in
    oc-dark)      MODE=dark;  LOOK=(-HQDebugSkin ${HQ_OC_SKIN:-oc-claw} -HQDebugDesktopLook YES) ;;
    native-dark)  MODE=dark;  LOOK=(-HQDebugDesktopLook NO) ;;
    native-light) MODE=light; LOOK=(-HQDebugDesktopLook NO) ;;
    *) echo "unknown variant $variant" >&2; exit 2 ;;
  esac
  xcrun simctl ui $U appearance $MODE
  for entry in $PAGES; do
    page=${entry%%@*}; tab=""; [[ $entry == *@* ]] && tab=${entry#*@}
    name=${page//:/-}; [[ -n $tab ]] && name=$page-$(print -r -- "$tab" | tr 'A-Z' 'a-z' | tr -cs 'a-z0-9' '-' | sed 's/^-//; s/-$//')
    file=$OUT/$name--$variant.png
    args=(-HQDebugResetTheme YES -HQDebugThemeSide openclaw $LOOK -HQDebugAppearance $MODE -HQDebugOpenClawPage $page)
    [[ -n $tab ]] && args+=(-HQDebugOpenClawTab "$tab")
    xcrun simctl terminate $U $BID >/dev/null 2>&1 || true
    [[ -n $LOG ]] && { sleep 0.3; echo "# $name--$variant" >> "$LOG" }
    if ! xcrun simctl launch $U $BID $args ${=HQ_OC_EXTRA} >/dev/null; then FAILED+=("$name--$variant (no launch)"); continue; fi
    settle
    if ! xcrun simctl spawn $U launchctl list 2>/dev/null | grep -q "UIKitApplication:$BID"; then
      FAILED+=("$name--$variant (the app is not running: a crash?)")
    fi
    xcrun simctl io $U screenshot "$file" >/dev/null 2>&1 || FAILED+=("$name--$variant (no picture)")
    echo "$file"
  done
done
xcrun simctl terminate $U $BID >/dev/null 2>&1 || true
if (( $#FAILED )); then print -l "FAILED:" $FAILED >&2; exit 1; fi
