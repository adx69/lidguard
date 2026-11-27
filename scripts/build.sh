#!/bin/zsh
set -eu
cd "${0:A:h:h}"
configuration="${CONFIGURATION:-release}"
identity="${SIGNING_IDENTITY:--}"
local_flags=()
if [[ "${LIDGUARD_SWIFTPM_NO_SANDBOX:-0}" == 1 ]]; then
    local_flags+=(--disable-sandbox --build-system native)
fi
scripts/swift-local build -c "$configuration" "${local_flags[@]}"
products="$(scripts/swift-local build -c "$configuration" --show-bin-path "${local_flags[@]}")"
mkdir -p dist
staging="$(mktemp -d "$PWD/dist/.bundle.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
bundle="$staging/LidGuard.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Library/LaunchDaemons"
install -m 644 Resources/Info.plist "$bundle/Contents/Info.plist"
install -m 644 Resources/*.helper.plist Resources/*.watchdog.plist "$bundle/Contents/Library/LaunchDaemons/"
install -m 755 "$products/LidGuard" "$products/LidGuardDaemon" "$bundle/Contents/MacOS/"
sign_flags=()
if [[ "$identity" != "-" ]]; then sign_flags+=(--options runtime --timestamp); fi
/usr/bin/codesign --force --sign "$identity" --identifier com.lidguard.daemon "${sign_flags[@]}" "$bundle/Contents/MacOS/LidGuardDaemon"
/usr/bin/codesign --force --sign "$identity" "${sign_flags[@]}" "$bundle"
/usr/bin/codesign --verify --deep --strict "$bundle"
/usr/bin/plutil -lint "$bundle/Contents/Info.plist" "$bundle"/Contents/Library/LaunchDaemons/*.plist
output="$PWD/dist/LidGuard.app"
# Only replace the generated product after its replacement is built and verified.
if [[ -d "$output" ]]; then mv "$output" "$staging/previous.app"; fi
mv "$bundle" "$output"
print -r -- "$output"
