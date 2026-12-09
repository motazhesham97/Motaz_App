# Follow-up Chronology And Configurable Reminder Time

## Findings

The previous sort used `first_seen_at` for every task, but populated it
inconsistently: credit-limit tasks used discovery time while invoice-gap and
expiry tasks used older due dates. Credit tasks therefore floated above the
other types. Equal-time fallback also began with the task type's name.

## Chronological Order

The list now uses comparable condition-occurrence timestamps, newest first,
matching the requested example of a later task appearing above an earlier one.
No type or priority is used to group the list.

- Credit alerts: one local ledger/window query determines the most recent
  below-to-at/above-limit crossing for the current outstanding balance. Ledger
  events include active invoices, receipts and returns; event time is not before
  the transaction's recorded creation time. This also handles a resolved balance
  crossing the limit again as a new episode.
- Invoice-gap alerts: last invoice date plus the configured interval, not before
  that invoice was entered. No-invoice clients use their creation date.
- Expiry alerts: production date plus shelf life, not before the line was entered.
- Existing stored occurrence times are corrected. Adopting the new credit episode
  identifier preserves legacy snoozes and notification identity.
- Exact-time ties use client name and persistent ID, never priority/type.
- Cards show the occurrence date/time. It is not claimed to be an OS notification
  delivery timestamp. For imported history it is reconstructed from stored events.

The financial balance formula, expiry eligibility, calling and snooze actions
are unchanged. All queries are local; no extra Railway/Neon polling is added.

## Time Control

The Follow-up screen has a persistent `وقت التنبيه اليومي` control above the list,
including when the list is empty. It opens Flutter's time picker with the current
hour/minute. The trailing control has stable dimensions while saving.

The selected time is stored as one minutes-since-midnight preference on this
device. Default remains 18:00. Invalid/missing values fall back safely. Foreground
and newly started background engines reload the preference instead of hardcoding
18 in the planner/native scheduling call.

Changing the time acquires the same cross-engine reminder lease used by normal
refresh. It saves the preference and immediately rebuilds the native schedule.
Stable IDs and changed timestamp payloads replace existing future alarms instead
of leaving a second schedule behind. An older refresh cannot run after the new
schedule commits. If native refresh fails after saving, background refresh is
requested and reads the saved value. Failure to save does not report success.

The new time also supplies the calendar-date snooze dialog. Existing absolute
snooze deadlines remain honored; changing the daily time does not wake a task
before its snooze deadline. OS delivery remains inexact as before.

This is runtime configuration, not source-code rewriting. Changing it needs no
internet, APK rebuild, server deployment or Neon migration. It is per-device,
not a new cross-device settings sync feature.

## Verification

Regression coverage includes hourly interleaving of all three types, old-state
repair while retaining snoozes, receipt resolution and a later threshold crossing,
preference persistence, planner minutes/day rollover, serialized old/new schedules,
native-failure fallback, picker save and actual screen order/date labels.

Formatting/static analysis remain manual by owner request. Tests use isolated
memory/temp databases and mock preferences/native scheduling. No production data,
Git commit/push or physical-device test is claimed. Final results follow below.

## Results

- Full Flutter suite: **243 passed**, exit code 0. Log:
  `build/test_artifacts/follow-up-order-time-tests.log`.
- `git diff --check`: exit code 0. No formatter or analyzer was run.
- ARM64 release APK build: exit code 0, 30,596,914 bytes at
  `build/app/outputs/flutter-apk/app-release.apk`.
- `adb devices`: no attached device. Real-phone background delivery remains a
  device acceptance check, not a claimed automated result.

```powershell
flutter --no-version-check test --no-pub --concurrency=1 --reporter expanded
flutter --no-version-check build apk --release --target-platform android-arm64 --no-pub
```

Install over the current app without clearing its data. In Follow-up, tap the
time beside `وقت التنبيه اليومي`, select a new hour/minute and confirm. The setting
persists across reopening; subsequent changes need no new build. Check mixed-type
order and the occurrence labels, then verify the chosen time on the actual phone.
