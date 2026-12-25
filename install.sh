#!/bin/bash
# Builds capybar into ~/.local/bin and registers it as a launchd agent that starts at login
# and restarts if it crashes (Quit stays quit until the next login). Run again after every
# change to rebuild and restart. Every install also syncs this working tree to the other Mac
# (vanilla <-> illinifellow, over ssh), installs it there and prints both versions; when the
# other Mac cannot be reached it says so and exits non-zero. --this-mac-only skips that step.
#
# The build goes to a temporary file beside the binary and replaces it only once it is built,
# signed and checked, so a failure leaves the installed capybar as it was.
set -euo pipefail
root="$(cd "$(dirname "$0")" && pwd)"
label="com.illinifellow.capybar"
binary="$HOME/.local/bin/capybar"
plist="$HOME/Library/LaunchAgents/$label.plist"
signing_identity_name="capybar local signing"
mkdir -p "$(dirname "$binary")" "$(dirname "$plist")"
built="$(mktemp "$(dirname "$binary")/.capybar-build.XXXXXX")"
staged_plist="$(mktemp "$(dirname "$plist")/.$label.XXXXXX")"
trap 'rm -f "$built" "$staged_plist"' EXIT
swiftc -O "$root"/Sources/*.swift -o "$built"
# macOS keeps privacy permissions only while the signature stays the same; an ad-hoc signature
# changes on every build. A code-signing identity named "capybar local signing" in the
# keychain, if present, gives every build the same one.
identity="$(security find-identity -v -p codesigning | awk -v name="\"$signing_identity_name\"" 'index($0, name) {print $2; exit}')"
if [ -n "$identity" ]; then
  codesign --force --sign "$identity" --identifier "$label" "$built"
fi
version="$("$built" --version)"
cat > "$staged_plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$label</string>
	<key>ProgramArguments</key>
	<array>
		<string>$binary</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<dict>
		<key>SuccessfulExit</key>
		<false/>
	</dict>
	<key>ProcessType</key>
	<string>Interactive</string>
</dict>
</plist>
PLIST
chmod 644 "$staged_plist"
mv -f "$built" "$binary"
mv -f "$staged_plist" "$plist"
launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
# bootout returns before the job is gone; bootstrapping too early fails with "5: Input/output error".
for attempt in 1 2 3 4 5 6 7 8 9 10; do
  launchctl print "gui/$(id -u)/$label" >/dev/null 2>&1 || break
  sleep 0.5
done
launchctl bootstrap "gui/$(id -u)" "$plist"
echo "capybar $version installed: $binary, agent $label"
[ "${1:-}" = "--this-mac-only" ] && exit 0
this_mac="$(scutil --get ComputerName)"
case "$this_mac" in
  vanilla) other_mac=illinifellow ;;
  illinifellow) other_mac=vanilla ;;
  *) echo "capybar: not installed on the other Mac: unknown Mac \"$this_mac\"" >&2; exit 1 ;;
esac
if ! ssh -o ConnectTimeout=10 -o BatchMode=yes "$other_mac" true 2>/dev/null; then
  echo "capybar: $other_mac is unreachable over ssh, installed on $this_mac only" >&2
  exit 1
fi
rsync -a --delete --exclude .build --exclude .git "$root/" "$other_mac:capybar/"
# Code signing needs the login keychain, which an ssh session finds locked.
ssh "$other_mac" '. ~/.cortex/env/macos-sudo.env && security unlock-keychain -p "$SUDO_PASSWORD" ~/Library/Keychains/login.keychain-db && bash ~/capybar/install.sh --this-mac-only'
echo "capybar $version on $this_mac, $(ssh "$other_mac" '~/.local/bin/capybar --version') on $other_mac"
