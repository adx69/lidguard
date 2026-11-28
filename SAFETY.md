# Safety and recovery

Keep the MacBook on a stable, adequately ventilated surface. Thermal state is a system signal and cannot guarantee protection from overheating. LidGuard leaves macOS thermal protections and authentication intact. The lock action requires a verifiable macOS lock screen and may require explicit Accessibility permission.

The absolute minimum is enforced on AC and battery. If power is lost at 70% with a 10 percentage-point budget, the session ends at 60% or at a higher reserve. With a 30% reserve and an outage beginning at 35%, it ends at 30%. A zero budget ends operation at the first detected battery draw. Low Power Mode automation is optional and requires a readable supported battery profile.

## What recovery covers

The helper restores settings on explicit stop, monitor failure, lease loss, IPC disconnect and thermal shutdown. A separate launchd watchdog can restore within approximately 19 seconds of the last heartbeat while macOS, the watchdog, the journal and the power service are responsive. A restarted helper or watchdog also processes an abandoned journal. Recovery preserves a pre-existing sleep override by declining to start. It never reasserts a flag another process has disabled. A concurrent write of the same global flag value cannot be attributed to a process. Use one system-wide sleep override utility at a time.

If the helper is frozen while holding the transaction lock, the watchdog can ask launchd to terminate the LidGuard helper and try again. A stuck kernel or power service, an inaccessible journal, a stalled helper whose termination fails, or simultaneous removal or failure of both jobs can prevent automatic restoration. An abrupt power loss can delay recovery until startup. The live override indicator confirms only the flag value. Apple firmware, power management, radio policy and sleep transitions determine actual operation with the lid closed.

## Manual recovery

Open the lid and use **Emergency Stop**. Check **Settings → Diagnostics** for the sleep override, recovery status and the last recorded error. Keep the app installed while cleanup is in progress. These commands inspect the flag and power profiles without changing them.

```sh
/usr/sbin/ioreg -r -n IOPMrootDomain -d 1 | /usr/bin/grep SleepDisabled
/usr/bin/pmset -g custom
/usr/bin/log show --last 15m --predicate 'subsystem == "com.lidguard"'
```

If services cannot recover, an administrator can inspect the root recovery record. Apply the commands below only if the journal and session history identify LidGuard as the owner and no other utility is using the setting. If the journal has `previousLowPower: 0` and the current battery profile still shows `lowpowermode 1`, restore that profile too. Keep the journal until the restored values have been verified and service cleanup is complete.

```sh
sudo /bin/cat /private/var/db/com.lidguard/lease.json
sudo /usr/bin/pmset -a disablesleep 0
# Only when the recorded prior battery-profile value was 0
sudo /usr/bin/pmset -b lowpowermode 0
```

Recheck the root-domain flag and use the uninstall instructions in [README.md](README.md). If ownership or the previous values are unclear, inspect the other power utility's configuration before changing settings.
