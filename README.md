# LidGuard

LidGuard is a native macOS menu bar app for keeping a MacBook awake with the lid closed. It supports timed sessions, **Lock & Keep Awake**, battery limits, and automatic cleanup through a privileged helper and an independent watchdog. Session history and diagnostics are stored locally.

LidGuard targets macOS 14 or later and builds with Swift 6. A local administrator installation ran both launchd services on Apple Silicon with macOS 27.2.1. Closed-lid behavior can vary by model and macOS release, so complete the [hardware checklist](TESTING.md) before depending on it.

## Install on your own Mac

The [local installation guide](LOCAL-INSTALL.md) covers building, administrator installation, updating, and removing LidGuard. It does not require a Developer ID certificate.

- Set your minimum reserve and outage allowance in **Settings → Power**. Short descriptions sit under each control. **More battery options** contains cumulative use, battery time, and Low Power Mode.
- Set a default duration and lid-open behavior in **Settings → Sessions**.
- Use **Settings → Diagnostics** to check the watchdog, confirm the sleep override, and view past sessions.

LidGuard opens inactive. By default, a session requires stable external power to start and stops at a 30% reserve or after consuming 10 percentage points during one outage, whichever comes first. See [SAFETY.md](SAFETY.md) for ventilation and recovery instructions.

## Build and try simulation

Run these commands from the project directory with a Swift 6 toolchain.

```sh
scripts/test.sh
scripts/build.sh
open dist/LidGuard.app
```

In **Settings → Advanced**, enable **Simulate sessions without changing system settings**. Start a session on simulated external power at 70%, switch to Battery, and lower charge to 60%. With the defaults, the session ends there. In a new simulated session, set the thermal condition to Serious to exercise the thermal stop.

The hardware probe reads power, lid, thermal, and sleep override state without administrator privileges.

```sh
dist/LidGuard.app/Contents/MacOS/LidGuardDaemon --probe
```

## Developer ID builds

For distribution, sign the app and daemon with the same Developer ID Application team. To try the signed build, first [remove any local installation](LOCAL-INSTALL.md#remove-or-update), then install the signed bundle as an administrator.

```sh
SIGNING_IDENTITY="Developer ID Application: Example (TEAMID1234)" scripts/build.sh
sudo /usr/bin/ditto dist/LidGuard.app /Applications/LidGuard.app
sudo /usr/sbin/chown -R root:wheel /Applications/LidGuard.app
sudo /bin/chmod -R go-w /Applications/LidGuard.app
```

In **Settings → Advanced**, choose **Enable Closed-Lid Services** and approve the services in **System Settings → General → Login Items & Extensions**. Confirm the watchdog is responding and the sleep override is disabled in **Diagnostics**. When removing this installation, open the lid and choose **Stop and Remove Services** before moving the app to Trash. If recovery is pending, keep the app installed and follow [SAFETY.md](SAFETY.md).

To package a signed build as a DMG and submit it to Apple's notary service, use:

```sh
SIGNING_IDENTITY="Developer ID Application: Example (TEAMID1234)" scripts/package.sh
xcrun notarytool submit dist/LidGuard.dmg --keychain-profile LidGuardNotary --wait
xcrun stapler staple dist/LidGuard.dmg
xcrun stapler validate dist/LidGuard.dmg
```

See [ARCHITECTURE.md](ARCHITECTURE.md), [PLAN.md](PLAN.md), and [CHANGELOG.md](CHANGELOG.md) for design, validation status, and changes.
