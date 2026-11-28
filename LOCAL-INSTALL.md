# Install LidGuard on your Mac without Developer ID

Use this procedure for a local build from this project. You need an administrator account on the Mac and Swift 6 Command Line Tools. The installer uses an ad-hoc signature and registers two root-owned launchd services. Each side of the app-to-helper connection checks the other executable's exact signature against an administrator-owned record. Gatekeeper and SIP settings are untouched.

## 1. Build and check

Open Terminal and run these commands as your regular user.

```sh
cd /path/to/lidguard
swift --version
scripts/test.sh
SIGNING_IDENTITY=- scripts/build.sh
scripts/local-install.sh check
```

If Swift is missing, run `xcode-select --install`, complete the macOS prompt, then repeat the commands. If the managed workspace blocks SwiftPM or `dsymutil`, use `LIDGUARD_SWIFTPM_NO_SANDBOX=1` in front of the test and build commands, or run the commands from a regular Terminal.

The check verifies both app signatures, both launchd plists and the daemon's signature check with a correct and an incorrect hash. It uses no administrator privileges and makes no power settings changes.

## 2. Install with your administrator approval

Quit any running copy of LidGuard. If you previously installed a signed copy, remove its services using [README.md](README.md). The local installer refuses to overwrite existing LidGuard files or jobs.

```sh
sudo scripts/local-install.sh install
open /Applications/LidGuard.app
```

Enter your Mac administrator password when Terminal asks. The installer installs the app, copies the helper into a protected system directory, records both signatures and registers the helper and watchdog. Registering them does not start a keep-awake session.

In the LidGuard menu bar, open **Settings → Diagnostics**. Confirm **Watchdog** says **Responding** and **Sleep override** says **Disabled**. If either status is missing, refresh Diagnostics and inspect the service state.

```sh
sudo launchctl print system/com.lidguard.helper
sudo launchctl print system/com.lidguard.watchdog
log show --last 10m --predicate 'subsystem == "com.lidguard"'
```

## 3. Test before relying on it

1. Connect a charger that can supply enough power, unplug external displays and keep the Mac ventilated. Start a timestamp log in a separate Terminal window.

   ```sh
   while :; do date '+%F %T'; sleep 2; done | tee /tmp/lidguard-lid-test.log
   ```

2. Click **Lock & Keep Awake**. Grant Accessibility permission if macOS requests it, then retry. Close the lid for a minute. Reopen it, verify normal authentication is required and check the log for gaps. Press **Control-C** in the logging terminal when done.
3. During a new session, unplug the charger and verify Diagnostics or the popover reports the outage and the expected battery cutoff. Use simulation to test cutoff values without draining the real battery.
4. With the lid open, force-quit LidGuard from Activity Monitor and verify the sleep override returns to `No`. Repeat with an attended restart to validate startup recovery. Stop and investigate if the flag remains enabled. Use [SAFETY.md](SAFETY.md) for recovery and [TESTING.md](TESTING.md) for the full hardware checklist.

```sh
ioreg -r -n IOPMrootDomain -d 1 | grep SleepDisabled
```

## Remove or update

Open the lid, choose **Emergency Stop** if a session is active and quit LidGuard. From the same project folder run:

```sh
sudo scripts/local-install.sh uninstall
```

The uninstaller stops the helper, verifies recovery through the same recovery journal and then removes the watchdog. It removes the app only if its signature matches the recorded installation. It preserves preferences and local history. If you enabled launch at login, disable it in LidGuard before uninstalling or remove the entry afterward in macOS System Settings.

To update, uninstall the installed build, repeat the build and check commands, and install the new build. The reinstallation records fresh hashes. macOS may ask for Accessibility access again after a rebuild.

Local build and signature checks passed, and both services were observed running after administrator installation. The hardware checklist covers the remaining physical tests.
