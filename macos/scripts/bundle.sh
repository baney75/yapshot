#!/bin/bash
# Builds Yapshot.app (universal: Apple silicon and Intel) into ./build.
#   scripts/bundle.sh            release build
#   scripts/bundle.sh --install  also copy to ~/Applications and register it
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=$(cat ../VERSION)  # one version for every platform
APP=build/Yapshot.app
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

ARCHS=(--arch arm64)
if xcrun --sdk macosx --show-sdk-path >/dev/null 2>&1 && [ "${YAPSHOT_ARM64_ONLY:-}" != 1 ]; then ARCHS+=(--arch x86_64); fi
swift build -c release "${ARCHS[@]}"
BIN=$(swift build -c release "${ARCHS[@]}" --show-bin-path)/Yapshot
bash scripts/check-date-imports.sh "$BIN"
cp "$BIN" "$APP/Contents/MacOS/Yapshot"

swift scripts/make-icon.swift build/Yapshot.iconset >/dev/null
iconutil -c icns build/Yapshot.iconset -o "$APP/Contents/Resources/Yapshot.icns"

sed "s/@VERSION@/$VERSION/g" Resources/Info.plist > "$APP/Contents/Info.plist"
# The `yapshot` command and the agent skill ship inside the app, so they update with it.
mkdir -p "$APP/Contents/Resources/bin" "$APP/Contents/Resources/skills"
cp Resources/yapshot "$APP/Contents/Resources/bin/yapshot"
chmod +x "$APP/Contents/Resources/bin/yapshot"
# `shotate`, the old name, works the same.
ln -s yapshot "$APP/Contents/Resources/bin/shotate"
cp -R ../skills/yapshot "$APP/Contents/Resources/skills/yapshot"
# What this build is, for the update check (docs/updates.md): the commit, the channel (stable when
# built from the release tag, otherwise nightly) and when it was built.
COMMIT=$(git rev-parse HEAD 2>/dev/null || echo unknown)
# SHOTATE_CHANNEL is what a Shotate build's updater sets when it updates to Yapshot.
if [ -n "${YAPSHOT_CHANNEL:-${SHOTATE_CHANNEL:-}}" ]; then CHANNEL=${YAPSHOT_CHANNEL:-$SHOTATE_CHANNEL}
elif ! git rev-parse --git-dir >/dev/null 2>&1; then CHANNEL=stable
# (Not `git describe`: the rolling `nightly` tag can sit on the same commit as a release.)
elif git tag --points-at HEAD 2>/dev/null | grep -qx "v$VERSION"; then CHANNEL=stable
else CHANNEL=nightly; fi
for kv in "YapshotCommit:$COMMIT" "YapshotChannel:$CHANNEL" "YapshotBuildDate:$(date -u +%Y-%m-%dT%H:%M:%SZ)"; do
  /usr/libexec/PlistBuddy -c "Add :${kv%%:*} string ${kv#*:}" "$APP/Contents/Info.plist"
done
# A stable local identity keeps the Screen Recording permission across rebuilds; ad-hoc is the fallback.
if [ "${YAPSHOT_ADHOC:-}" != 1 ] && IDENT=$(scripts/signing-identity.sh 2>/dev/null); then
  codesign --force --sign "${IDENT%%$'\t'*}" --keychain "${IDENT#*$'\t'}" --identifier com.baney.yapshot "$APP"
else
  ADHOC_NOTE="note: signed ad-hoc, so macOS will ask for Screen Recording again after each update"
  echo "$ADHOC_NOTE" >&2
  codesign --force --sign - --identifier com.baney.yapshot "$APP"
fi
codesign --verify "$APP"
echo "built $APP ($VERSION, $(lipo -archs "$APP/Contents/MacOS/Yapshot"))"

if [ "${1:-}" = "--install" ]; then
  DEST="$HOME/Applications/Yapshot.app"
  # Upgrades can start from either bundle ID.
  # Matches GUI app processes only; headless `--cli` helpers (such as `--cli mcp`) are not quit by
  # osascript and keep their mapped binary across a bundle swap.
  running() {
    YAPSHOT_BIN="$DEST/Contents/MacOS/Yapshot" awk '
      BEGIN { bin = ENVIRON["YAPSHOT_BIN"] }
      {
        cmd = $0
        sub(/^[[:space:]]+/, "", cmd)
        if (cmd ~ /[[:space:]]--cli([[:space:]]|$)/) next
        if (cmd == bin || index(cmd, bin " ") == 1 \
            || cmd ~ /^\/.*\/Shotate\.app\/Contents\/MacOS\/Shotate([[:space:]]|$)/ \
            || cmd ~ /^\/.*\/Snapmark\.app\/Contents\/MacOS\/Snapmark([[:space:]]|$)/) {
          found = 1; exit
        }
      }
      END { exit(found ? 0 : 1) }
    ' < <(ps -ww -eo args=)
  }
  # Quit by bundle ID (lets open editors save) instead of killing anything with a matching name.
  for id in com.baney.yapshot com.baney.snapmark; do
    osascript -e "if application id \"$id\" is running then tell application id \"$id\" to quit" >/dev/null 2>&1 || true
  done
  for _ in $(seq 1 50); do running || break; sleep 0.2; done
  if running; then
    echo "Yapshot is still running; quit it from the menu bar and run this again." >&2
    exit 1
  fi
  rm -rf "$DEST"
  mkdir -p "$HOME/Applications"
  cp -R "$APP" "$DEST"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$PWD/$APP" 2>/dev/null || true
  # Remove any stale LaunchAgent that still targets Shotate.app or Snapmark.app (it would otherwise
  # KeepAlive-loop once the old bundle is removed; Open at login uses SMAppService instead).
  LEGACY_AGENT="$HOME/Library/LaunchAgents/com.baney.snapmark.plist"
  if [ -f "$LEGACY_AGENT" ] && grep -Eq '(Shotate|Snapmark)\.app' "$LEGACY_AGENT" 2>/dev/null; then
    launchctl bootout "gui/$(id -u)" "$LEGACY_AGENT" >/dev/null 2>&1 || launchctl unload -w "$LEGACY_AGENT" >/dev/null 2>&1 || true
    rm -f "$LEGACY_AGENT"
    echo "removed stale LaunchAgent $LEGACY_AGENT"
  fi
  # The old app goes only once Yapshot.app is in place, so a failed copy leaves a working app.
  for LEGACY in "$HOME/Applications/Shotate.app" "/Applications/Shotate.app" \
                "$HOME/Applications/Snapmark.app" "/Applications/Snapmark.app"; do
    [ -d "$LEGACY" ] || continue
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$LEGACY" 2>/dev/null || true
    if rm -rf "$LEGACY" 2>/dev/null; then echo "removed the old $LEGACY"; else echo "remove the old $LEGACY yourself (it needs an administrator)" >&2; fi
  done
  open "$DEST"
  echo "installed $DEST"
  # `yapshot` (and `shotate`, the old name) on the PATH, and the skill where coding agents look, as
  # links into the app. A link into the old Shotate.app is ours too. Anything else is left alone.
  ours() { case "$(readlink "$1" 2>/dev/null)" in */Yapshot.app/Contents/*|*/Shotate.app/Contents/*) return 0 ;; esac; return 1; }
  link() {
    if [ ! -e "$2" ] && [ ! -L "$2" ]; then ln -s "$1" "$2" && echo "linked $2"
    elif ours "$2"; then ln -sfn "$1" "$2" && echo "linked $2"
    else echo "left $2 as it is (not Yapshot's link)"; fi
  }
  mkdir -p "$HOME/.local/bin"
  link "$DEST/Contents/Resources/bin/yapshot" "$HOME/.local/bin/yapshot"
  link "$DEST/Contents/Resources/bin/shotate" "$HOME/.local/bin/shotate"
  for SKILLS in "$HOME/.claude/skills" "$HOME/.codex/skills" "$HOME/.agents/skills"; do
    [ -d "$SKILLS" ] || continue
    link "$DEST/Contents/Resources/skills/yapshot" "$SKILLS/yapshot"
    # The skill was called shotate: drop that link so agents see one copy.
    if ours "$SKILLS/shotate"; then rm "$SKILLS/shotate" && echo "removed the old $SKILLS/shotate"; fi
  done
fi
[ -z "${ADHOC_NOTE:-}" ] || echo "$ADHOC_NOTE"
