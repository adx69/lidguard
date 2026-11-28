# LidGuard implementation plan

## Feasibility

- [x] Inspect the development host and SDK. The host reports macOS 27.2.1 (26B131), arm64 and Swift 6.4.2. Full Xcode is unavailable. Command Line Tools supply the macOS SDK.
- [x] Inspect battery, assertions and root-domain properties without changing them. This host exposes `SleepDisabled` and `AppleClamshellState`. It reported AC power while discharging, so power delivery and charging cannot be inferred from the AC label alone.
- [x] Review Apple's power APIs and comparable tools. Use IOPowerSources notifications and ProcessInfo thermal state. Use the fixed privileged `pmset -a disablesleep` operation with kernel readback for closed-lid operation. Use a local simulation for development. See ARCHITECTURE.md for sources and compatibility limits.
- [ ] Validate privileged and closed-lid behavior on a physical MacBook after explicit authorization, including restart and hardware lock verification.

## Delivery

- [x] Build and test deterministic battery, thermal and session policies. All 15 Swift Testing tests pass.
- [x] Implement the signed XPC helper, durable recovery and separately supervised watchdog. Gate real sessions on explicit enrollment of both services.
- [x] Build the native menu bar UI, settings, notifications, history and diagnostics.
- [x] Build the release app bundle and document installation, recovery and hardware testing.
- [x] Create and checksum-verify the compressed DMG with macOS DiskImages.
- [x] Verify app launch, read-only hardware sampling and ad-hoc bundle signatures. The probe reported Nominal thermal condition, an open lid, AC with battery discharge and SleepDisabled off.
- [ ] Verify Developer ID signing and Service Management enrollment.

## Local installation

- [x] Add administrator installation and cleanup scripts, separate launchd plists and exact local signature checks.
- [x] Build the local app, pass all 15 policy and recovery-model tests, and verify correct and incorrect daemon pins without privilege.
- [x] Confirm the local administrator installation and verify both launchd jobs are running.
- [x] Simplify the menu bar and settings, verify first-action settings window presentation, and add inline battery setting descriptions.
- [ ] Complete the live authenticated connection and physical lid, lock screen, power and recovery checklist.
