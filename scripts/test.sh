#!/bin/zsh
set -eu
cd "${0:A:h:h}"
flags=(--disable-xctest)
developer="$(/usr/bin/xcode-select -p)"
# Recent standalone Command Line Tools store the testing plugin in a nested directory.
if [[ -f "$developer/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib" ]]; then
    flags+=(-Xswiftc -plugin-path -Xswiftc "$developer/usr/lib/swift/host/plugins/testing")
fi
if [[ "${LIDGUARD_SWIFTPM_NO_SANDBOX:-0}" == 1 ]]; then
    flags+=(--disable-sandbox)
fi
exec scripts/swift-local test "${flags[@]}" "$@"
