# Testing LidGuard

## Automated checks

Run `scripts/test.sh` with Swift 6. This suite exercises the state machine with synthetic samples and the sleep transaction with an in-memory settings adapter. It covers exact baselines and boundaries, the four requested examples, reserve on AC, zero budget, direct battery start, unstable and insufficient external power, cumulative and time limits, settings edits, thermal transitions, missing readings, lid opening, explicit and timer stops, permission errors, readback failures, conflict detection, lease expiry, boot mismatch and repeatable cleanup.

Automated tests do not register services, use administrator credentials, change sleep settings or request real sleep. The standalone Command Line Tools build on the development host required `LIDGUARD_SWIFTPM_NO_SANDBOX=1` within the managed workspace to run SwiftPM. The managed workspace's filesystem and network permissions still apply.

## Hardware checklist

Use a local administrator build or an explicitly approved Developer ID build on an attended, ventilated MacBook. Both services were observed running after local installation. The remaining physical behaviors require this checklist. Capture the OS build, Mac model, charger wattage, battery percentage and connected peripherals with each run. Export diagnostics and capture `pmset -g log` around the test interval.

| Check | Expected result |
| --- | --- |
| Enrollment and authenticated XPC | Both launchd jobs are running. The installed app reaches the helper and shows the watchdog responding. A client that fails the selected signing or local pin requirement is rejected. |
| Sleep override and restore | Start on stable AC. Read `SleepDisabled = Yes`. End the session and confirm `SleepDisabled = No`. Check the original power profiles, display settings and any untouched keys. |
| Work with lid closed | With no display, mouse, keyboard, dock or dummy plug attached, run a terminal job that appends timestamps to a file every few seconds. Start LidGuard, close the lid for at least a minute, and then inspect gaps and sleep log entries. Repeat using Battery mode. |
| Background Wi-Fi | Add periodic requests to a trusted endpoint during the closed-lid test. Confirm timestamps, network successes, and continuation of the same process. |
| Native lock | Use Lock & Keep Awake, close the lid, and reopen it. The system requires normal authentication. Repeat with Accessibility permission revoked and confirm LidGuard refuses the lock action. |
| Display and lid option | With the lid open, check ordinary display timeout. With End session when the lid opens enabled, close and reopen the lid and confirm the session ends while the terminal job continues. |
| Unplug and reconnect | Unplug on AC at a known charge. Check baseline, cutoff, and depletion. Reconnect briefly and unplug again, then repeat after at least 30 seconds of stable power. Check the original baseline is retained during the brief interruption and replaced after stable restoration. |
| Insufficient source | Use a low-wattage charger that makes the battery discharge under normal workload. Confirm LidGuard reports the draw and applies the corresponding battery policy. |
| Low Power Mode | Record the battery profile before starting. Enable automation and exercise AC and battery transitions. Verify the prior battery profile is restored after stop. |
| Timed and scheduled sessions | Test a short custom duration, a scheduled end in a few minutes and an extension. Check timing and termination reasons. |
| GUI crash or stall | Force-quit the app during an active session. Repeat with the GUI process suspended past its lease and then resumed. Watch the flag reset and verify the session stays stopped. |
| Helper crash and watchdog | Stop the helper process while keeping its launchd job and the watchdog enrolled. Confirm restoration and that a session is never automatically recreated. Exercise watchdog-only recovery by suspending the helper while its launchd job remains enrolled. Confirm any watchdog intervention targets only that helper. |
| Reboot and logout | Reboot or log out during a controlled session. Confirm the override is restored after startup, any owned Low Power Mode change is restored, and LidGuard opens inactive. |
| Thermal paths | Use simulation for Fair, Serious and Critical transitions. If macOS naturally reports an unsafe thermal state during an attended run, check for a verified stop and sleep request. Avoid inducing unsafe heat. |
| External override | With another authorized utility already holding the global override, verify LidGuard refuses to start and leaves that utility's state intact. |
| Uninstall | Stop, verify restoration, remove services through the app, then confirm both jobs are absent and the system sleeps normally. |
