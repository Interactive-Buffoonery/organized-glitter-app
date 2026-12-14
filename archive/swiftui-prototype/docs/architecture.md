# Native architecture

The app supports iPhone and iPad from iOS and iPadOS 26.0. APIs introduced
after iOS 26 require availability checks.

## Boundaries

- `OrganizedGlitter/App` owns configuration, session state, and root navigation.
- `OrganizedGlitter/Networking` owns concrete PocketBase requests.
- `OrganizedGlitter/LocalLibrary` owns durable records, queued edits, and sync.
- Feature folders own their views and feature-local state.
- `OrganizedGlitter/Design` owns native styling. See the
  [design rules](../../../DESIGN.md) and [SwiftUI details](design.md).
- The mobile snapshot includes company and publisher names. The detail
  screen reads an optional website from the matching account's list entry
  online. It verifies the ID, owner and name before displaying a link.
- `BackendContract.json` pins the backend source contract used for integration
  validation.

The web repository owns the schema, hooks and migrations. The native source
pin for PocketBase 0.43.0 was checked with the Swift client against a
disposable database using the schema and hooks at `f62d50c3`. The web
upgrade check exercised the 14 migrations from `dd61349a` to `6d63ba09`.
The progress photo endpoint added after that check uses the same schema.
Verify production deployment again before release.

## Data policy

- PocketBase is the only identity system and backend.
- Credentials are stored in Keychain.
- The account-scoped SwiftData library and bounded private artwork cache
  intentionally supersede the earlier in-memory-only client policy. SwiftData
  contains downloaded records and pending supported edits; PocketBase remains
  authoritative for shared data and authorization.
- Library reads and writes flow through the account-scoped `LibrarySession`.
- SwiftData stores downloaded records, the last verified user, and pending
  metadata edits. CloudKit synchronization is explicitly disabled.
- Local saves commit the displayed change and retry operation together before
  the editor reports success. Unacknowledged operations retain stable IDs.
- A complete PocketBase snapshot replaces confirmed server state; failed
  snapshots never imply deletion. Pending changes remain an overlay.
- The mobile apply route checks ownership, changed fields, and related lifecycle
  fields atomically. Conflicts preserve local edits for explicit resolution.
- Creation, deletion, uploads, taxonomy, account preferences, and book page-count
  changes remain online operations. Server hooks continue to own page generation.
- Local data is separated by backend and user ID, protected by Apple file
  protection, and excluded from device backups. Unsent edits exist only on this
  device until synchronized; uninstalling the app removes them.
- Explicit sign-out requires confirmation before discarding pending changes and
  removes the local account library and downloaded artwork. Authentication
  failure locks the account without deleting unsent work.
- Artwork is stored in a bounded, account-scoped cache without token-bearing
  URLs. Cache-only URLs cannot trigger network downloads. Online file requests
  require a file token and the configured backend origin. Successful snapshots
  prune files no longer referenced by the accessible library.

See [the offline library contract](offline-library.md) for rollout and tests.

## Kit photos and backups

A kit can have a cover and up to 20 separate album photos. Cover and album
changes run online through `LibrarySession`. Read the current files and revision
before submitting one partial update with `X-OG-Expected-Revision`. Check the
cover against the one the editor opened, including on retry. A new cover
moves the old one into the album. Making an album photo the cover frees a
slot for the old cover, so this swap works even at capacity. If a change
would exceed capacity or the previous cover cannot be retained, keep the
original photos and let the user decide what to remove. On a server without
an album field, replacing an existing cover requires explicit confirmation
for that same photo. A bulk import cannot provide that confirmation.

An export with album photos uses archive schema 5. It keeps album paths in
order and the cover in its own field. Archives without album photos still
use schema 4 with color keys or schema 2 otherwise. Check album support
before creating missing projects on restore. A missing ZIP entry counts as
a warning. Restore the kit and the available photos in order, then check
the saved count. Some servers have the album field but their restore hook
only saves the cover. For a pending create with recorded upload paths, an
empty album and revision zero, send just those files with an expected
revision of zero. A concurrent change stops the write. After an interrupted
create, compare any saved originals in order with the ZIP before confirming
recovery. Keep an existing kit's album intact and report when its backup
photos were skipped. Record the submitted paths in the protected receipt.
A repaired ZIP with the same
manifest can supply new photos. Report those as skipped on retry so the
user knows which album needs attention. Changing the limit requires
coordinating the PocketBase file field, request sizes, web and native
clients, and both archive readers.

When restoring progress notes, match each saved note at most once. Reserve
IDs from interrupted restores and matching source records first. For other
records with the same date and caption, compare the original photo bytes
by SHA-256. Two photos logged on the same day can both have empty captions.
If the ZIP lacks a photo, skip the empty note or hash "caption:" followed
by the note ref to keep its caption separately. A repaired ZIP can then
restore the complete note once without overwriting the earlier caption.
If an older restore used the full ID for just the caption, use "photo:"
followed by the ref for the recovered note and report the separate entry.
Reserve all three IDs before comparing other notes, even when replaying a
partial ZIP after the user edited the recovered photo or deleted a caption.
If both photo IDs hold text alone, check for another matching photo first,
then report the unresolved photo instead of overwriting either note.

The original note can still have its photo when the export could not
fetch it. Match that source ID by day and trimmed caption. When a kit note
ID is rejected, check whether it belongs to another kit in this account.
Only then retry with the first 15 hex digits of SHA-256 over the original
restore ID, a null byte and the destination kit ID. Recognize this ID
on replay so editing a restored caption does not create another note.

Book covers and page counts also use the online revision check. Compare
the cover filename for a photo edit, or the original record timestamp when
a page-count edit can change multiple fields. When a save conflicts, show
the latest book alongside the proposed edits and check it again when the
user continues. Preserve the fields and tags they did not edit. Continuing
returns to the draft. Only Save sends the changes, with the reviewed
revision for a page count or the reviewed filename for a cover. Ordinary
metadata edits still use the offline queue.

## Progress photos

To make a progress photo the kit cover or the first page photo, send
`noteId`, `filename` and `expectedPhoto` to
`POST /api/detail/{kind}/{id}/progress-photo`. Keep both filenames from
the preview. Send an empty string for a missing destination photo. In one
transaction PocketBase checks the owner, parent, both filenames and space
in the album or gallery. It copies the original, keeps the old artwork
and leaves the journal entry intact. If the response is lost, review the
refreshed photos before another change.

An attachment edit uses the progress note record endpoint. Check the
parent, current filename and any fields being changed just before the
upload. Send only the new photo and changed fields. Progress notes have
no server revision, so another edit to the same field can still arrive
between the check and the update. Keep the draft on a failed save and
avoid resubmitting an unconfirmed change automatically.

## Page status and Stats

Page status changes use the same queued mobile operation from the book grid
and page detail. Only a fresh acknowledgement can establish an undo action.
A replay can contain another device’s newer values. Hide Undo when the local
record no longer matches the acknowledgement or has pending changes. Save
the inverse through the same queue and clear only a finish date introduced
by that change. The mobile endpoint checks lifecycle fields atomically.

Stats loads server totals online. Monthly detail uses the same date-only
boundaries as the web, from the first of the selected month up to the first
of the next. Count dated kits even if they moved to another shelf, and include
only pages still marked completed. The Home snapshot uses the downloaded
library, so it remains available offline.

## Page color references

Each coloring page can have a printed color strip and a separate set of
swatches. The two records have independent photos, notes and retry receipts.
Use the current page and account to load both. Sorting by `kind` checks for
support on pages with no references yet. On older servers, fall back to a
single strip. Check support again before a swatch write because older hooks
accept that request and apply it to the strip. Restoring a backup with
swatches also requires the field before the first write.

## Randomizer history

The Classic Randomizer selects from a frozen, account-owned library pool with
an equal chance for every selected item. Repeats are allowed. Skipping the
animation reveals the same winner; it does not create another draw.

`LibrarySession` reads the existing PocketBase `randomizer_spins` collection
and records completed draws online. The initial history read requests eight
recent rows; Show More History requests up to fifty. History remains separate
from filter and result state, and navigation rechecks the current owned library.
Legacy or malformed optional metadata falls back to the saved top-level fields.

Each frozen draw dispatches at most one creation in the app session. There is
no backend idempotency key, offline queue, or automatic POST retry after an
ambiguous outcome. Spin creation explicitly disables the transport's authentication
refresh-and-replay behavior; terminal authentication recovery runs after write
accounting unwinds. Other creates and GET requests retain their existing refresh
policy. GET refreshes can reconcile history without repeating a creation. Accepted creates trigger a bounded GET refresh at the current eight/fifty-row
limit so other clients’ history appears. Acknowledged saves remain acknowledged
if that read fails. The immediate refresh preserves its acknowledged row and
reads retain concurrent acknowledgements; later reads remain authoritative. Terminal history auth
failures use session recovery after write accounting unwinds, preserving pending
library edits.
Failed and uncertain local draws retain their frozen item title and existing failure
message alongside history when a later draw replaces the result. The current result
shows its own message once; failure announcements are tracked once per draw while
the page is visible. Uncertain draws offer GET-only history refresh and never
replay creation. These local receipts and titles clear on account close.
History is held in account-scoped session memory and clears when that session
closes; the downloaded SwiftData library does not include spin history.

## Analytics consent

The shared `users.analytics_opt_out` account setting remains online-only. A
separate device-local pause stops collection and new batch requests immediately,
even offline, without changing or queuing the account setting. This pause lasts
for the signed-in app session; account refreshes cannot clear it. A confirmed
online analytics save can clear it, unless the user paused again during that save.
Restarting the app or signing out ends the session pause. Previously collected
events are not deleted, and requests already in flight may finish.

Connected foreground clients with configured, enabled collection refresh consent
every 30 seconds so opt-outs from another device propagate while the app stays
open. Successful refreshes apply the server choice without first cycling SDK
consent. Failed or unreadable refreshes pause collection. Paused, opted-out,
unconfigured, offline, and inactive clients do not poll. Scene activation,
reconnection, Account refresh, and preference writes still reload account state;
remote opt-in is picked up at those refresh points.

## Free native app

All native features are free. Voluntary website support grants no app features,
content, or account privileges. The app contains no payment processing,
contribution prompts, checkout links, or payment-dependent access.

## Dependency policy

Use SwiftUI, Observation, URLSession, AuthenticationServices, Keychain
Services, PhotosPicker, OSLog, XCTest, and Swift Testing before adding a
dependency. Add a dependency only for a demonstrated platform gap.

## Release gates

`BackendContract.json` records a pinned backend commit, PocketBase version, and
schema hash. The current unit test checks that these fields are populated and
have expected lengths; it does not verify the referenced source, runtime
compatibility, or which revision is deployed to production. There is currently
no automated source contract verification workflow in this repository.

Before App Store submission, the release owner must separately verify:

- The app price is free and submitted metadata matches the free product.

- The submitted build, App Store compatibility metadata, and release notes all
  state iOS and iPadOS 26.0 as the minimum.
- Deployed backend Git revision.
- Production PocketBase version.
- Account isolation and offline session restoration.
- Collection authorization.
- Backup retention and isolated restoration.
- Account deletion and provider revocation.

The source includes native email/password registration, verification-email
requests, and password-reset confirmation. Password reset uses the canonical
HTTPS route documented in `password-reset-links.md`. Native verification and
email-change confirmation accept the canonical HTTPS routes
`/auth/verify-email/<token>` and `/auth/confirm-email-change/<token>`. The
confirmation requests go directly to the canonical PocketBase backend without
the active account credential. The app refreshes only the existing session
after confirmation and preserves pending library edits if sign-in is required.

Email links open on the web. The verification request and change-email screens
also accept a link pasted by the user for confirmation in the app. Older native
builds handle only password-reset links. Adding the other two paths to the
existing site's association file would cause those builds to intercept and
ignore them. Keep web handoff compatible with supported releases and verify it
with a signed build before enabling automatic opening from Mail.

A compact editor owns the sheet until the person saves or dismisses it.
Opening a second sheet at the root can drop the draft. If an account link
arrives while editing, the editor shows a notice and the app opens the link
when the sheet closes. A regular-width iPad inspector can stay open during
confirmation.

Before checking a tap from Mail, confirm all of the following.

- The live association file lists
  `7CNK4YPCQX.com.interactivebuffoonery.organizedglitter` with
  `/auth/verify-email/*`.
- The PocketBase application URL is `https://organizedglitter.app`, and the
  verification template links to `{APP_URL}/auth/verify-email/{TOKEN}`.
- The installed build includes native email-link support and uses the
  canonical backend. A local `POCKETBASE_BASE_URL` override makes the sheet
  refuse the link.
- The device has fetched the updated association. Apple's cache can trail a
  deployment, so reinstalling the app does not always refresh it immediately.

Then use a disposable unverified account. Tap the email button in Mail with the
app closed, running while signed out, and running while signed in to another
account. The Verify email sheet should open each time. Confirm verification
once, then sign in with the verified account.

The native account-deletion flow uses the guarded backend contract in
[`account-deletion/contract.md`](account-deletion/contract.md). Account settings
opens a native deletion screen. A verified existing password, Apple, Google or
Discord identity must authorize a new proof before a separate destructive
confirmation. Step-up responses never replace the app session or link accounts.
The Keychain intent is scoped to backend and account and is saved before
verification and again before the destructive request. Ambiguous outcomes lock
account access and retain local edits. Recovery precedes session restoration.

A validated deletion response starts durable local removal using the existing
library markers. Credentials, library records and pending edits, artwork,
in-memory caches and the audited PostHog SDK disk queues are removed. Local
cleanup and vendor cleanup are separate states. A server receipt with pending
vendor cleanup is never presented as vendor erasure. The native backend pin
remains unchanged until the deployed contract is verified.

A normal authentication failure preserves downloaded libraries and pending
edits. The backend has no trustworthy remote-deletion signal for other devices;
401 alone never proves deletion. The signed-out screen offers explicit,
confirmed device-only removal of retained libraries for the configured server.
It also offers sign-in to recover access. This action uses removal markers and
never calls server deletion. It cannot resolve a submitted deletion intent;
that flow stays locked until a valid same-proof receipt confirms deletion.

Privacy Policy and Terms use the live public web pages. Support uses
`support@organizedglitter.app`; account-deletion support is recovery help after
an unresolved result, rather than the normal in-app deletion route.
