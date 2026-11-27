#!/bin/zsh -f
set -eu
setopt extendedglob
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 022
cd "${0:A:h:h}"

source_app="$PWD/dist/LidGuard.app"
app=/Applications/LidGuard.app
helper_parent=/Library/PrivilegedHelperTools
managed="$helper_parent/com.lidguard.local"
jobs=/Library/LaunchDaemons
helper=com.lidguard.helper
watchdog=com.lidguard.watchdog
records=/private/var/db/com.lidguard

fail() {
    print -ru2 -- "$*"
    exit 1
}

protected() {
    local item="$1" owner mode
    [[ -e "$item" && ! -L "$item" ]] || return 1
    read -r owner mode <<< "$(/usr/bin/stat -f '%u %OLp' "$item")"
    [[ "$owner" == 0 && "$mode" == [0-7]## ]] && (( (8#$mode & 8#22) == 0 ))
}

signature_hash() {
    local item="$1" output hash
    output="$(/usr/bin/codesign -dv --verbose=4 "$item" 2>&1)" || return 1
    hash="$(print -r -- "$output" | /usr/bin/awk -F= '/^CDHash=/{print $2}')"
    [[ "$hash" == [0-9a-f]## && "${#hash}" == 40 ]] || return 1
    print -r -- "$hash"
}

verify_pin() {
    local item="$1" identifier="$2" hash="$3"
    [[ "$hash" == [0-9a-f]## && "${#hash}" == 40 ]] || return 1
    /usr/bin/codesign --verify --strict -R="identifier \"$identifier\" and cdhash H\"$hash\"" "$item"
}

verify_build() {
    local bundle="$1" daemon="$2"
    /usr/bin/codesign --verify --deep --strict "$bundle"
    verify_pin "$bundle" com.lidguard.app "$(signature_hash "$bundle")"
    verify_pin "$daemon" com.lidguard.daemon "$(signature_hash "$daemon")"
    /usr/bin/plutil -lint Resources/LocalLaunchDaemons/*.plist
}

verify_system_directories() {
    local item
    for item in /Library "$helper_parent" "$jobs"; do
        [[ -d "$item" ]] && protected "$item" ||
            fail "Expected a root-owned directory without group or other write access at $item."
    done
}

require_admin() {
    (( EUID == 0 )) || fail "Run this step with sudo."
    verify_system_directories
}

remove_job() {
    local name="$1"
    if /bin/launchctl print "system/$name" >/dev/null 2>&1; then
        /bin/launchctl bootout "system/$name"
    fi
}

case "${1:-}" in
    check)
        (( EUID != 0 )) || fail "Run the build check without sudo."
        verify_system_directories
        daemon="$source_app/Contents/MacOS/LidGuardDaemon"
        verify_build "$source_app" "$daemon"
        "$daemon" --verify-local-pin "$(signature_hash "$daemon")"
        if "$daemon" --verify-local-pin 0000000000000000000000000000000000000000 2>/dev/null; then
            fail "The daemon accepted an incorrect pin."
        fi
        print -r -- "Build, launchd plists and local signature checks passed."
        ;;
    install)
        require_admin
        [[ -d "$source_app" && ! -L "$source_app" ]] || fail "Build dist/LidGuard.app before installing."
        for item in "$app" "$managed" "$jobs/$helper.plist" "$jobs/$watchdog.plist" "$records/lease.json"; do
            [[ ! -e "$item" && ! -L "$item" ]] || fail "Resolve the existing LidGuard installation or recovery at $item first."
        done
        for name in "$helper" "$watchdog"; do
            if /bin/launchctl print "system/$name" >/dev/null 2>&1; then
                fail "An existing LidGuard job is loaded. Remove it before installing locally."
            fi
        done
        stage="$(/usr/bin/mktemp -d "$helper_parent/.lidguard-stage.XXXXXX")"
        trap '/bin/rm -rf -- "$stage"' EXIT
        /usr/bin/ditto "$source_app" "$stage/LidGuard.app"
        /usr/sbin/chown -R root:wheel "$stage/LidGuard.app"
        /bin/chmod -R go-w "$stage/LidGuard.app"
        /usr/bin/install -d -o root -g wheel -m 755 "$stage/managed"
        /usr/bin/install -o root -g wheel -m 755 "$stage/LidGuard.app/Contents/MacOS/LidGuardDaemon" "$stage/managed/LidGuardDaemon"
        verify_build "$stage/LidGuard.app" "$stage/managed/LidGuardDaemon"
        app_hash="$(signature_hash "$stage/LidGuard.app")"
        helper_hash="$(signature_hash "$stage/managed/LidGuardDaemon")"
        "$stage/managed/LidGuardDaemon" --verify-local-pin "$helper_hash"
        printf '{"app":"%s","daemon":"%s"}\n' "$app_hash" "$helper_hash" > "$stage/managed/trust.json"
        /bin/mv "$stage/managed" "$managed"
        trap 'print -ru2 -- "If setup stopped partway through, run sudo scripts/local-install.sh uninstall."; /bin/rm -rf -- "$stage"' EXIT
        /bin/mv -n "$stage/LidGuard.app" "$app"
        verify_pin "$app" com.lidguard.app "$app_hash"
        for name in "$watchdog" "$helper"; do
            /usr/bin/install -o root -g wheel -m 644 "Resources/LocalLaunchDaemons/$name.plist" "$jobs/$name.plist"
            /bin/launchctl bootstrap system "$jobs/$name.plist"
        done
        trap '/bin/rm -rf -- "$stage"' EXIT
        print -r -- "Local LidGuard services registered. Open /Applications/LidGuard.app and check Settings → Diagnostics."
        ;;
    uninstall)
        require_admin
        [[ -d "$managed" ]] && protected "$managed" &&
            protected "$managed/trust.json" && protected "$managed/LidGuardDaemon" ||
            fail "A trusted local installation could not be found."
        app_hash="$(/usr/bin/plutil -extract app raw -o - "$managed/trust.json")"
        daemon_hash="$(/usr/bin/plutil -extract daemon raw -o - "$managed/trust.json")"
        verify_pin "$managed/LidGuardDaemon" com.lidguard.daemon "$daemon_hash"
        remove_job "$helper"
        recovered=false
        for attempt in 1 2 3 4 5 6; do
            if "$managed/LidGuardDaemon" --local-recover; then recovered=true; break; fi
            /bin/sleep 1
        done
        [[ "$recovered" == true ]] || fail "Recovery is still pending. Leave the watchdog installed and follow SAFETY.md."
        remove_job "$watchdog"
        /bin/rm -f -- "$jobs/$helper.plist" "$jobs/$watchdog.plist"
        /bin/rm -- "$managed/LidGuardDaemon" "$managed/trust.json"
        /bin/rmdir "$managed"
        if [[ -e "$app" || -L "$app" ]]; then
            if protected "$app" && verify_pin "$app" com.lidguard.app "$app_hash"; then
                /bin/rm -r -- "$app"
            else
                print -ru2 -- "The application at $app differs from the locally installed build. It was left in place."
            fi
        fi
        print -r -- "Local LidGuard services removed."
        ;;
    *) fail "Usage: scripts/local-install.sh check | install | uninstall" ;;
esac
