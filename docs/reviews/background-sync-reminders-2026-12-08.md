# Android Background Sync And Local Follow-up Reminders

## Approved Behavior

The later [chronology/time update](follow-up-order-time-2026-12-09.md) makes the
daily reminder time editable in Follow-up; 18:00 remains its initial default.

- Android WorkManager, without a permanently running foreground service or FCM.
- Save business changes locally first. Upload when network constraints permit.
- Check for remote changes even when the local outbox is empty.
- Separate local notifications for each task, daily at 18:00 in the device's
  timezone. Notification delivery does not require internet.
- Credit-limit notifications omit balances and limits. In-app amounts remain.
- Call and snooze actions on every task type. Snooze choices: one/two/three days,
  one week, one calendar month, or a chosen date.

## Findings And Fixes

The screenshot reports `HttpException: Software caused connection abort`, not
proof of a server crash. Previously it fell into the generic error handler.
In-process timers did not constitute persistent Android background scheduling.
Interrupted `IN_PROGRESS` entries were excluded from ordinary pending processing.
Notifications were aggregate counts emitted from a widget listener.

- Register unique connected-network upload work and 15-minute periodic sync.
  Pending writes, returning to the foreground, and network restoration also
  request sync. One-off work preserves an existing worker instead of cancelling
  it. Expedited work uses an ordinary-work fallback on quota exhaustion and is
  enabled only on Android 12+, avoiding unsupported legacy foreground handling.
- A persisted, expiring SQLite lease with heartbeats serializes sync engines.
  Only its owner recovers interrupted outbox/attachment rows. Ownership checks
  fence late push responses and pull pages after an engine loses the lease.
- Persist retry deadlines. Socket/HTTP aborts, timeouts, rate limits and temporary
  gateway failures retry automatically. Auth/validation errors are not disguised
  as connectivity failures. Conflicted dependencies do not start a 10-second
  server-polling loop.
- Commit acknowledgement and entity status in one local transaction. A newer
  local edit remains pending when an older upload finishes; its base version is
  advanced to the acknowledged version rather than discarding the edit.
- Restore credentials from shared storage on resume, including credentials
  refreshed by a different engine. Avoid duplicate auth validation per cycle.
- Persist full-reconcile checkpoints: ordinary pulls remain incremental, with
  a daily full fallback instead of restarting a full scan in each new worker.
- SQLite table revision triggers identify managed tables actually changed by
  another connection. Resume does not invalidate every business table merely
  because a sync lease or health check ran.
- Database export uses SQLite `VACUUM INTO` to take a consistent standalone
  snapshot, including committed WAL changes. It no longer checkpoints and then
  copies a database file while background writes may be taking place.

## Reminder Persistence And Scheduling

Local schema version **14** adds `follow_up_task_states` and nullable
`sync_outbox.next_attempt_at`. Reminder identity, occurrence, ordering timestamp
and snooze survive reopening the database. Completed conditions remove their
state; a different last invoice/production date starts a different occurrence.
Tasks sort newest occurrence first across types, not by type priority.

A network-independent periodic worker refreshes the local schedule. Native
notifications are prepared in advance, normally seven days per task, with stable
per-task/per-date IDs. Refreshing a schedule does not emit another immediate
notification. Future invoice/expiry deadlines and snoozes are scheduled no earlier
than their eligibility date. The plan is bounded to 450 pending alarms; its
lookahead shortens for large task sets, and excess beyond that raises an explicit
error rather than silently dropping tasks.

Reminder refreshes use their own cross-engine lease. The current stored occurrence
and snooze are checked around scheduling so a stale worker cannot restore an old
snoozed notification. Resolving or snoozing a task cancels its notifications.
The notification tap opens Follow-up. Phone actions use `ACTION_DIAL`, not direct
calls, so no `CALL_PHONE` permission is needed. A missing phone shows a message.
Calling alone does not resolve a financial condition or dismiss a task.

Snooze preferences are **local to this device** in this change. No backend entity
or Neon migration was added for cross-device snoozing. Existing product shelf
life and unpaid-product eligibility rules are preserved; no fixed 14-day policy
or new pre-expiry warning period was invented.

## Dependencies And Platform Setup

Existing Riverpod, Drift, connectivity, auth and device-info packages are reused.
Added Workmanager 0.9.0+3 for persistent work; flutter_local_notifications 19.5.0
for native alarm delivery; timezone and flutter_timezone for device-local 18:00.
These versions are compatible with the project's declared Flutter/Dart floor.
Android setup adds boot rescheduling, a monochrome notification icon and required
Java desugaring. No permanent-service or exact-alarm permission is requested.
The dynamically referenced notification icon is retained in `res/raw/keep.xml`
so release resource shrinking cannot silently remove it.
The timezone plugin's Kotlin Gradle plugin is aligned to the app's existing
2.2.20 toolchain rather than downloading its legacy 1.7.10 compiler. This override
is scoped to that plugin and does not force Kotlin standard-library versions.
CI now generates the ignored Drift output before testing/analyzing the app.

## Verification

Each new test file was executed immediately. Regression tests cover leases across
independent connections, crash recovery, aborted requests, HTTP error categories,
durable retry timing, acknowledgement during editing, schema 13-to-14 upgrade,
snooze across database restart, product expiry, chronological ordering, separate
privacy-preserving daily plans, calendar-month boundaries, dialing and snooze UI.
All use isolated local databases/fakes; no production requests are made.

The first full regression run exposed an old test resetting only `retry_count`.
It now advances an injected clock to the persisted retry deadline instead of
modifying infrastructure internals or sleeping. The focused rerun passed.

The final full Flutter run completed with **218 tests passed**, exit code 0.
The debug bundle build and `git diff --check` also completed with exit code 0.
The full test log is under `build/test_artifacts/background-tests.log` (ignored).
The additional backup test writes through an independent WAL connection and
checks snapshot integrity, preserved pending work and unchanged source data.

Observed commands:

```powershell
flutter --no-version-check pub get
dart run build_runner build --build-filter=lib/core/database/app_database.g.dart
flutter --no-version-check test --no-pub --concurrency=1
flutter --no-version-check build bundle --debug --no-pub
git diff --check
```

Formatting and static analysis remain manual by owner request. No commit, push,
Railway deployment, production database access or data reset was performed.
Android device tests are not claimed: `adb devices` returned no attached devices.
The final ARM64 release APK build succeeded on 2026-12-09, exit code 0:

```powershell
flutter --no-version-check build apk --release --target-platform android-arm64 --no-pub
```

Output: `build/app/outputs/flutter-apk/app-release.apk`, 30,334,514 bytes.
Android `aapt`/`aapt2` inspection confirms the retained notification icon,
notification permission, scheduled-notification receivers, boot receiver and
WorkManager initialization/job service in the actual APK. The build still emits
existing future-compatibility notices for Gradle/AGP/Kotlin; these are not build
failures. The project still uses its existing debug signing configuration for
release builds; no signing keys or distribution settings were changed.

## Device Acceptance

1. Install the new APK over the existing installation with the same signing key;
   back up first and do not clear app data. Approve notifications.
2. Create an invoice/payment offline, then leave the app and lock the screen.
   Reconnect without opening the app; allow Android to schedule the queued work.
   Reopen and verify remote acknowledgement, amounts and absence of duplicate rows.
3. Leave while syncing and return. Temporary aborted connections should retry,
   while genuine auth/conflict problems remain visible without losing local data.
4. Confirm that a second device's changes can be downloaded without first creating
   a local transaction, and that unchanged data does not flash during refresh.
5. Check separate reminders at 18:00 with internet disabled and the app closed.
   Credit-limit notifications must not contain financial amounts.
6. Snooze each task type, reopen the app, and confirm absence before the selected
   deadline. Add a new invoice/pay the debt/void or return goods as appropriate;
   obsolete tasks and pending notifications must disappear.
7. Check saved/missing phone numbers and the six snooze choices. Reboot the phone
   and verify rescheduling. Notification dismissal alone must not change balances.

Android can delay inexact alarms and WorkManager in idle states even if the user
did not enable Battery Saver. Screen lock is supported; device power-off and
Force Stop are not continuous-execution guarantees. Local reminders use the last
locally known data and cannot discover remote edits while offline.
The 18:00 target uses inexact alarms, not an exact-alarm entitlement. Android may
deliver it later. See the official [alarm documentation](https://developer.android.com/develop/background-work/services/alarms?hl=en)
and [WorkManager scheduling documentation](https://developer.android.com/develop/background-work/background-tasks/persistent/getting-started/define-work).

Retries reuse entity/outbox UUIDs and the existing version/conflict protocol.
This patch does not claim a new server-side exactly-once receipt ledger or add a
new financial conflict policy. Attachment-provider deduplication after a lost
remote acknowledgement is likewise not newly guaranteed.

## Manual Commands

```powershell
Set-Location D:\dev\Motaz_App\motaz_app\motaz_app_flutter
dart format lib test
flutter analyze
flutter test --no-pub --concurrency=1
flutter build apk --release --target-platform android-arm64
```

ARM64 APK: `build/app/outputs/flutter-apk/app-release.apk`.
No new server deployment or Neon schema migration is required for these changes.
