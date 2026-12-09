# Session Coordination, Party Filters And Sold Products

## Scope

- Fix session refresh races between the foreground and Android background engine.
- Restore background sync timestamps immediately on resume and keep the open
  sync information sheet reactive.
- Add name/description suggestions and date filters inside every party account.
- Add the general Sold Products report with client/product quantities, per-product
  totals and the existing Arabic PDF export path.

No server endpoint, protocol, Neon migration or business-data reset is needed.
No new dependency is introduced. Existing unrelated working-tree edits are kept.

## Authentication

The SDK serializes refreshes within one provider instance, not across engines.
The previous local revision counter had the same boundary. A second engine could
rotate a refresh token while another request still used its old value.

`AuthSessionGuard` now uses the existing persisted SQLite lease mechanism with
separate `auth.refresh` and `auth.storage` keys. A generic database lease is shared
with sync/reminders; the old sync import remains a type alias for compatibility.

- Restore reads local storage only, under the short storage lock.
- All JWT refresh entry points, including automatic request-header refresh,
  acquire the refresh lease and read the latest stored credentials.
- The SDK JWT provider is reused, with an operation-scoped credential snapshot
  instead of an uncontrolled mid-request reload.
- Normal validation does not force rotation of a still-valid access token.
- Refreshed or rejected credentials are saved/cleared only if the stored session
  still matches the operation's snapshot and ownership remains valid.
- A caller timeout does not release the lease before the underlying request ends.
- Explicit logout clears local credentials before waiting for the server. Its
  revocation request uses the captured header, and has no late storage cleanup
  that could erase a subsequent login.
- Temporary failures retain local access. Genuine rejection of the current
  credentials still requires sign-in; authentication checks are not bypassed.

This is not a new server-side refresh-response replay/grace-period protocol.
A server rotation whose response is permanently lost can still require sign-in.
Existing credentials remain in the original preferences store, not the business
database or its exported backups. A secure-storage migration is outside this patch.

## Sync State

`refreshPersistedState` reads stored timestamps without acquiring the sync lease.
Resume calls it before requesting another cycle. A busy cycle schedules a retry
instead of silently returning a new empty UI state. The information sheet watches
live state/counts rather than capturing them when opened.

Successful outbox acknowledgement records `upload` in the same local transaction
as completion. Only full-cycle success records `success`. An empty outbox alone
does not invent a successful upload. Background work no longer reports success
for every state except `waiting`.

## Party Filters

Search matches word prefixes in transaction titles and notes. Suggestions start
at two normalized characters, support multiple words and are not truncated to
five matches. They respect the selected date range. Choosing a suggestion closes
the overlay/keyboard; clearing restores all matching dates.

The account balance remains the complete account balance. A separate filtered
net total summarizes visible transactions. Date filters use inclusive start and
exclusive end; the selected final calendar day is included. The generic date
picker is shared with reports, preserving existing imports through an export.
Party data now watches distributions, withdrawals and manual adjustments.

## Sold Products

Route: `/reports/sold-products`, linked from the reports list.

One grouped local query joins active invoices, invoice lines, clients and products
using the invoice date interval. Grouping is by client/product IDs, not labels or
unit price. Product totals are derived from exactly the same rows. The report
watches relevant invoice-line, invoice, client and product changes only.

Quantities are **gross units sold on active invoices in the selected interval**.
This quantity report does not silently subtract returns, include free samples,
calculate revenue or include voided invoices. Existing sales/returns reports are
unchanged. Historical sales remain included when a client/product becomes inactive.

PDF uses Cairo fonts, the existing colors, A4, RTL columns, the export worker,
pagination limits and platform save flow. Filename uses the section and export
date, e.g. `المنتجات المباعة 09-12-2026.pdf`.

## Verification

New regression tests cover independent database connections/session managers,
implicit header refresh, UI timeout, stale rejection, logout and a new login.
Existing auth startup tests retain their offline/revocation coverage. The genuine
rejection assertion now checks local clearing without an extra server sign-out.

Additional tests cover background timestamp hydration while a lease is held,
live sync-sheet updates, party search/date boundaries, selection and keyboard
dismissal, grouped quantities, voided invoices, empty periods, and report layouts
at 390x844 and 1200x900. All databases are isolated memory/temp databases.

Arabic PDFs were rendered with Poppler and visually inspected. A 180-row export
paginates to eight A4 pages. UI/PDF samples are under ignored
`motaz_app/motaz_app_flutter/build/test_artifacts/`.

Final run: **234 Flutter tests passed**, exit code 0. Log:
`build/test_artifacts/auth-party-products-tests.log`.

The final ARM64 release build succeeded, exit code 0:

```powershell
flutter --no-version-check test --no-pub --concurrency=1 --reporter expanded
flutter --no-version-check build apk --release --target-platform android-arm64 --no-pub
```

APK: `build/app/outputs/flutter-apk/app-release.apk`, 30,334,550 bytes.
SHA-256: `F0B09CBE019920DD041E2E99D3BA6236BFEC35FCCC30F4656E374211C65404E6`.
The actual APK's ARM64 AOT library contains the new auth lock keys, report route
and party-search identifier; it is not an older leftover artifact.

`git diff --check` passed. Existing Gradle/AGP/Kotlin future-compatibility notices
remain, but did not fail the build. Signing configuration is unchanged.
Analysis and formatting remain manual by owner request. No commit, push, Railway
deployment, production database access or physical-device execution is claimed.

## Device Acceptance

1. Install over the current app without clearing its data. A session already
   revoked by the previous version may need one new sign-in.
2. Create an offline transaction, reconnect, leave and repeatedly return during
   sync. Confirm that background acknowledgement appears without a forced logout.
3. Open sync details while waiting, then complete sync: timestamps/counts should
   change without reopening the sheet. Temporary network failure must not remove
   local credentials.
4. In each party account, search from two letters, complete a second word, select
   a suggestion, clear it and change date bounds. The full balance must stay the
   same while visible rows and their filtered net change.
5. Open Reports > Sold Products, choose a known invoice interval and compare each
   client/product quantity and product total with invoice lines. Export PDF and
   verify the Arabic text, date range, totals and saved filename.

Manual owner checks:

```powershell
Set-Location D:\dev\Motaz_App\motaz_app\motaz_app_flutter
dart format lib test
flutter analyze
```
