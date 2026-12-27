# Changelog

All notable changes to HistoryLib are documented here. This project adheres to
[Keep a Changelog](https://keepachangelog.com/) and uses [Semantic Versioning](https://semver.org/).

## [1.5] - 2026-12-27

This release ships for Apple platforms (iOS, iPadOS, and macOS). Android and
Windows releases remain in development; their backend improvements are included
in source only.

### Added

- **Annual Review** (seasonally visible in December and January): an interactive
  year-in-review deck summarizing total visits, saved records, active days,
  year-over-year comparison, browsing rhythm and peak hours, busiest day and
  longest streak, top sites with favicons, multi-browser breakdown, and a
  shareable poster image with a privacy toggle to hide visited domain names.
- **This Day in History**: a vertical timeline of saved history records from the
  same local calendar month and day in earlier years, with browser opening,
  Internet Archive lookup, and URL copying. Automatically hides when no earlier
  records exist for the day.
- **Minimal Review Style** setting (iOS/iPadOS Settings, macOS Settings, and
  iCloud KVS sync): switches Annual Review and This Day in History to plain
  system colors matching Light and Dark Mode instead of vivid gradients.
- **CSV export** for portable analysis of saved history records alongside
  Safari, Google Takeout, and HistoryLib `.hlz` formats.
- **Open in Internet Archive** context-menu action on history entries to view
  archived snapshots via the Wayback Machine.
- **Domain and single-day site deletion**: batch-delete by domain (with an
  explicit option for subdomains) in Manage, and delete a site's entries for a
  specific local day from a record's context menu when deletion is enabled.
- **macOS keyboard shortcuts**: `⌘F` to focus search, `⌘I` to import, and
  `⌘1`–`⌘3` to switch between Summary, Library, and Manage tabs.
- Localized `NSPhotoLibraryAddUsageDescription` in all six product languages for
  saving Annual Review poster images to Photos.

### Changed

- Moved Apple history import, export, search scanning, and batch deletion onto
  background actors with independent `ModelContext` instances to keep the UI
  responsive on large libraries.
- Replaced `fetchOffset`-based scans across Apple directory building, summary
  generation, duplicate cleanup, exports, and search pagination with keyset
  cursor pagination and `propertiesToFetch` to avoid quadratic scan overhead and
  bound memory growth on large libraries.
- Pushed date ranges, browser, domain, and initial keywords down into SQLite
  `#Predicate` queries during Apple search while retaining exact post-filtering.
- Added 64 KB buffered file writes and throttled progress callbacks for Apple
  Safari, Google Takeout, and HistoryLib `.hlz` exports, plus `JSONDecoder` reuse
  during Safari and Chrome imports.
- Added an in-memory decoded thumbnail cache for Apple favicons, compiled HTML
  parsing regular expressions once, and moved thumbnail decoding off the main
  actor.
- Cached SwiftUI directory and grouped-search structures and precomputed group
  day-start lists to eliminate redundant recomputations during UI updates.
- Merged post-mutation directory and summary rebuilds into a single background
  pass and debounced summary snapshot refreshes after single-record deletes.
- Refined the Library keyword search bar with a native capsule Liquid Glass
  surface, isolated focus state, and full-bar tap targeting to eliminate square
  corners and tap stutter.
- Optimized Windows and Android backend streaming I/O, Room/SQLite queries,
  encryption buffering, and favicon caching.

## [1.4] - 2026-11-16

This release ships only for Apple platforms (iOS and macOS). Android and
Windows releases are deferred; their source is not a shipping claim.

Apple Intelligence interpretation and AI-backed Siri search are disabled in this release.
Manual keyword search and structured filters remain available.

### Added

- Editable search filters for literal terms, domain, browser, and local dates.
- Google Takeout-compatible Chrome history JSON export.
- Observed sync activity and the last successful upload/download time in Manage
  for the current app session.
- Full resources for the six United Nations official languages.
- Apple privacy manifest and isolated, synthetic-data automated test tooling.
- Default-on macOS privacy lock using native local authentication, with an
  opt-out in app Settings. iOS uses Apple's system Lock App feature.
- A voluntary developer-support page in Manage with five StoreKit 2 consumable
  tip products, Apple payment handling, and a dedicated thank-you screen.
- Context menus for history entries on iOS and macOS with browser opening, full
  URL copying, and setting-controlled deletion.
- A configurable history-entry tap/click action: do nothing, copy the full URL,
  or open it in the browser, with browser opening as the default.
- Clear buttons for keyword search, advanced-search text inputs, and archive
  password fields; passwords remain masked.
- A Help topic for feedback, with GitHub Issues and private email contact.
- Local and iCloud KVS build-version protection, with confirmed local-only
  recovery and an explicit option to resume sync after upgrading.

### Changed

- iCloud availability and sync errors no longer govern history write access.
  Local changes remain available when the primary store opens; storage recovery
  modes remain read-only.
- Removed HistoryLib's own iCloud switch. Sync now follows system iCloud
  settings; a previously disabled in-app switch no longer prevents syncing.
  Manage shows account availability and local/cloud record counts. Use Change
  iCloud Settings to open system settings and manage HistoryLib's access.
- Manage shows cache/data/database sizes directly and refreshes diagnostics only
  while visible and active. Clear Cache also releases loaded search results and
  attempts a SQLite-managed checkpoint of completed database journals.
  App size is shown separately, and database journals are included in Database.
- Summary distinguishes saved records from stored visit totals, adds active-day
  metrics and date coverage, and shows browser/site visit breakdowns. Monthly
  activity scrolls horizontally with year-month labels and automatic chart
  scaling; selecting a top site opens its history search.
- Rebuild derived summaries and directory counts when the app build changes.
  Summary loading and replacement are scoped to the generating build.
- Adaptable tab/sidebar navigation, compact/regular library layouts, retained
  navigation routes, and fold-aware scrollable transfer progress for iPhone Duo.
- Library search uses a Liquid Glass keyword field in the default mode. Advanced
  search keeps its dedicated entry and no longer exposes duplicate iOS search
  controls.
- Search and tip confirmation copy is complete for all six product languages.
- Tip confirmation separates voluntary support, feature access, Apple payment
  handling, and the final question. Connecting to Apple blocks navigation and
  tab switching without hiding those controls. Cancelled payments stay silent;
  successful payments open the dedicated thank-you screen.
- Apple implementation, development, compatibility, layout, and dependency
  documentation is centralized in `platforms/apple/Documentation.docc`.
- Repository structure separates native clients from shared specifications and
  synthetic fixtures. The native `.hlz` v1 archive format remains unchanged.

### Fixed

- Check local and known iCloud build versions before opening the database and
  observe later iCloud KVS updates. Confirmed recovery resets only this device
  on restart and uses a separate local-only library, without cloud deletions.
  Resuming sync requires an upgrade and explicit confirmation. KVS enforcement
  is eventual and cannot retrofit protection into previously shipped clients.
- Handle delayed and interrupted tips through StoreKit transaction updates and
  unfinished transactions without a developer server. Retry missing tip
  products every five seconds while Support Us remains visible, stopping when
  the page is left.
- Align Release intent validation with the disabled AI/Siri integrations.
- Honor the iPhone direct-results preference with Advanced Search enabled.
- Use a consistent Library background around the keyword search field.
- Show brief floating Liquid Glass feedback when copying full URLs by tap,
  long-press, or right-click, positioned above the iPhone tab bar.
- Bound cloud record-count checks so failures transition from Checking to an
  unavailable state instead of remaining there indefinitely; shorten the idle
  sync activity label.
- Prevent history mutations when persistent storage fails and only an in-memory
  recovery store is available.
- Cancel old search pages and clear their cursors when search conditions change.
- Complete translations for ZIP import entry-count and size-limit errors.
- Limit favicon discovery to the site origin, removing recorded URL paths,
  queries, fragments, and credentials from discovery requests.
- Remove unusable Apple Intelligence and AI-backed Siri controls and actions
  while preserving manual advanced search and the keyword App Shortcut.

### Security

- Bound JSON and ZIP import memory, decompression, and response-body handling;
  preserve timestamp precision and saturate visit-count merges instead of
  allowing unsafe overflow or unbounded retention.

## [1.3] - 2026-08-13

### Added

- Smart import for Chrome history exported through Google Takeout as a JSON
  file, folder, or ZIP archive.
- A Help page that explains HistoryLib's import options and introduces
  HistoryLib Helper for importing history from computers and additional
  browsers.

### Changed

- Large Google Takeout exports are now parsed as a stream and saved in batches
  to keep memory use bounded during import.
- Import guidance now includes Google Takeout alongside Safari exports and
  HistoryLib `.hlz` archives.

### Security

- Strengthened temporary-file protection for browser history extracted from
  Safari and Google Takeout ZIP archives.

## [1.2] - 2026-07-15

### Added

- Optional password protection for HistoryLib `.hlz` exports. Protected
  archives use Argon2id password-based key derivation and authenticated
  XChaCha20-Poly1305 streaming encryption; passwords remain hidden and are
  never stored by the app.
- Record counts for every year, month, and day in the Library, backed by a
  device-local count cache so large libraries can restore their directory
  structure without a full scan on every launch.
- Clear Cache now reports clearable cache and non-clearable data separately
  before asking for confirmation.

### Changed

- Import is now a single smart action that recognizes supported Safari exports
  and HistoryLib archives automatically, and rejects files whose format cannot
  be identified.
- Clear Cache now removes the app's cache and temporary files as well as the
  Library count cache, cancels in-progress site-icon downloads, and clearly
  explains what cannot be removed.
- The iCloud sync information dialog now explains that sync scheduling, status,
  and record-level control are managed entirely by Apple.
- Collapsing a year or month now releases its loaded record rows and
  cancels stale page loads, reducing memory use in very large libraries.

### Fixed

- Fixed a serious crash that could occur when expanding or collapsing a
  year or month containing a large number of history records.
- Fixed missing year and month record counts.
- Fixed ZIP export path handling across `/var` and `/private/var`, which could
  cause Safari or HistoryLib archive creation to fail on macOS.
- Strengthened temporary-file cleanup and protection for imports, exports, and
  password-protected archives.

## [1.1] - 2026-06-29

### Added

- Import now shows a progress bar with a Cancel button, like export, so large
  imports no longer look frozen. `.hlz` imports report determinate progress;
  Safari imports report per-file progress.
- Full localization for **English (US)** and **Simplified Chinese**, covering
  in-app strings, dynamic status/alert messages, enum labels, and the iOS
  Settings bundle. The App Store now lists both languages
  (`CFBundleLocalizations`).
- New app icon with light, dark, and tinted appearances (Icon Composer `.icon`).
- SwiftData indexes on `Item.visitedAt` and `Item.uniqueKey` for much faster
  browsing, search, export, and deduplication on large libraries.

### Changed

- Changing the iCloud Sync setting now applies on the next launch, and the app
  tells you a relaunch is required; history changes stay protected until then so
  on-device data cannot diverge from the selected mode.
- Deduplication now **merges** duplicate visits (visit counts are summed) instead
  of discarding them — both at import time and in the background cleaner.
- `.hlz` exports record the app's real version (read from the bundle).

### Fixed

- **Importing `.hlz` / `.zip` archives failed on iOS** with "ZIP entry path is
  outside destination directory." The archive safety check now validates each
  entry's relative path instead of comparing absolute paths, which broke on iOS
  because the temporary directory resolves through a `/var` → `/private/var`
  symlink. (Did not reproduce on macOS.)
- `.hlz` import now validates the whole archive (checksums and record counts)
  before importing anything, so a corrupt archive imports nothing; each record is
  decoded only once instead of twice.
- Search no longer silently skips matches that fall past a per-page scan window,
  and no longer blocks the UI while scanning.
- The batch-delete screen no longer runs a database count query on every redraw.
- Restored the `remote-notification` background mode required for CloudKit sync.

## [1.0]

- Initial release: import Safari history exports and HistoryLib `.hlz` archives;
  browse by year/month/day; search; summary snapshots; export to Safari ZIP and
  `.hlz`; deduplicate; optional iCloud sync.
