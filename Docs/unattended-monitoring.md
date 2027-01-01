# Unattended monitoring

The station can run on its own: scheduled sessions at set times, alert rules
that post notifications, and a summary report each day and after each
session. Everything is under the **Monitor** menu and in the **Monitoring**
window (⇧⌘M). The master switch, **Unattended Monitoring**, is off by
default. While it is off, no schedule runs and no alert fires. The carrier
log is kept either way.

## Scheduled sessions

Each session has a local start time and a length. It runs every day, on the
days you pick, or once at a set date. A session can:

| Action | What it does |
|---|---|
| Watch | Keeps the receiver running, so the carrier log, alerts and summary cover the session. Stores no raw signal. |
| Record | Records the raw signal of the displayed channel for the whole session (SigMF, in Recordings). Recordings grow fast: 16 MB/s at 2 MS/s (cf32), nearly 58 GB an hour. |
| Survey | At the end, saves a background survey (floor, percentiles, occupancy) for comparing later. It covers the session or the waterfall's history depth, whichever is shorter. |
| Scan | Runs the automatic scanner (Receiver > Scan) over the session's range, or over the plan set up in the Scan window when no range is set. The plan's other settings (dwell, revisits, precision) apply, and its ranges are left as they were. The scan stops when the session ends and its results are saved like any scan. If it cannot start, the session watches and says why in its summary. |

A session can also tune to a frequency first and tune back when it ends. If
no receiver is open when a session starts, the station opens the last one
used (also after Stop) and closes it again at the end. **Run Now** starts a
session at once for its usual length, to try it out. **End Now** ends it
early and still writes its summary.

### Sleep

- **Keep the Mac awake** (Reports and Power tab): never, during sessions
  (the default), or whenever monitoring is on. This stops idle sleep only. A
  MacBook still sleeps when its lid closes unless it has an external display.
- A Mac that is asleep when a session should start misses that session. To
  wake it for early sessions, schedule a wake in System Settings or with
  `sudo pmset repeat wake MTWRFSU 05:55:00`.
- After a sleep, the receiver is reopened as before (Phase 1 sleep handling).
  The noise-floor baselines start over after a sleep or a retune, so these do
  not count as a rise.

## Alert rules

Every alert is written to the alert log and listed in the Alerts tab. A rule
can also post a notification, play a sound, and (for carrier rules) save the
carrier's raw signal and a waterfall picture. Each rule has a quiet time (no
second alert within it), and can be limited to scheduled sessions.

| Rule | Fires when |
|---|---|
| Carrier comes on | A carrier that matches the criteria appears. The criteria are shared with the automatic save rules: frequency range, modulation class, status (new, returning, changed), bandwidth and SNR. A rule that names a modulation waits for the measurement (about a second of signal). Each transmission alerts once. |
| Beacon misses its slot | A carrier that comes back at a steady period (irregularity under 0.2, at least three appearances) is more than half a period late. Each missed slot alerts once. Uses the carrier memory, so it also works for beacons first seen before a restart. |
| Noise floor rises | The floor of a band (or the whole span) stays a set number of dB above its baseline for a set time. The floor is the lower-quintile level, read once a second. The baseline follows only while the floor is normal, so a rise cannot hide itself. A level that stays up for a whole baseline period becomes the new baseline. |

Examples in the **Add Rule** menu: "New PSK on 40 m" (PSK, 7.0 to 7.3 MHz,
new), "Beacon missed", and "Noise floor up 6 dB". **Send Test Notification**
lets macOS ask for permission before the first real alert. Notifications
show as banners with their sound even while the app is in front. If macOS
has them turned off for the app, or their alert style is None, a line under
the button says so, with **Open Notification Settings**. Each rule and
session has an On/Off switch at its left; a card that is off is dimmed.

## Summary reports

Reports are Markdown files in `Recordings/Reports`:

- **Daily**: the 24 hours before the set time (00:05 by default). If the Mac
  was asleep at that time, the report is written when monitoring next runs
  that day.
- **Per session**: when a session ends, with notes on what it did (opened the
  receiver, tuned, recording file, anything that failed).
- **On demand**: Tools → Monitoring → Write Summary of the Last 24 Hours.

A report has an overview (time receiving, transmissions, came on and went
off, most on at once, sweeps, alerts, noise floor and occupancy), counts by
modulation and status, the alerts, the busiest frequencies, regular carriers
with their periods, the longest transmissions, and an hour-by-hour table of
floor, occupancy and new carriers. Levels are dBFS unless the receiver is
calibrated.

## Files

All in Application Support (`open-SIGINT-station/Session`), never in the
repository:

| File | Contents |
|---|---|
| `monitoring.json` | Schedules, rules and the monitoring settings. |
| `Monitoring/alerts-YYYY-MM-DD.jsonl` | One line per alert (UTC days). |
| `Monitoring/samples-YYYY-MM-DD.jsonl` | One line a minute while receiving: floor, occupancy, carriers on, center frequency and sample rate. |

They hold no serial numbers or locations.

## For developers

The logic is in the `SIGINTOperations` module, which has no views and needs
no window.

- `Monitoring.swift` holds the plain rules: `CarrierCriteria` (shared with
  `CarrierSaveRule` and `CarrierQuery`), `AlertRule`, `AlertEngine`,
  `NoiseFloorTracker`, `MonitorSchedule`, `MonitorScheduler`,
  `MonitorSettings` and the JSON-lines store. `MonitorSummary.swift` builds
  and renders the report from the carrier log (`CarrierLog.swift`).
- `MonitorRunner` puts them to work: a 5 s tick for schedules, beacons,
  pending recordings and the daily report; a once-a-second floor read from
  the waterfall lines; carrier rules as carriers come on.
- `MonitorStation` is the list of what the runner asks for: tune, open or
  close the receiver, record, scan, save, log and notify. In the app
  `StationController+Monitoring.swift` answers. In `MonitorRunnerTests` a
  stand-in does, so those tests need no receiver and don't wait.
- A Scan session starts and stops the automatic scanner (`startScan` /
  `stopScan`), and stops only the scan it started.
