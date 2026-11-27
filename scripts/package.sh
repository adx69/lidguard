#!/bin/zsh
set -eu
cd "${0:A:h:h}"
[[ -d dist/LidGuard.app ]] || scripts/build.sh
/usr/bin/codesign --verify --deep --strict dist/LidGuard.app
staging="$(mktemp -d "$PWD/dist/.package.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
mkdir "$staging/image"
/usr/bin/ditto dist/LidGuard.app "$staging/image/LidGuard.app"
ln -s /Applications "$staging/image/Applications"
/usr/bin/hdiutil create -fs HFS+ -srcfolder "$staging/image" -volname LidGuard -format UDZO "$staging/LidGuard.dmg"
if [[ "${SIGNING_IDENTITY:--}" != "-" ]]; then
    /usr/bin/codesign --sign "$SIGNING_IDENTITY" --timestamp "$staging/LidGuard.dmg"
    /usr/bin/codesign --verify "$staging/LidGuard.dmg"
fi
/usr/bin/hdiutil verify "$staging/LidGuard.dmg"
mv -f "$staging/LidGuard.dmg" dist/LidGuard.dmg
print -r -- "$PWD/dist/LidGuard.dmg"
