# Mihon features Manako doesn't have yet

Written 2026-11-30, compared against Mihon 0.21 (the reference APK in the parent folder) and the app as of `c3c1775`.
Sizes: **S** ≈ under an hour, **M** ≈ a few hours, **L** ≈ a day or more.
Priority is for how the owner uses the app: webtoon reading, Arabic sources, about 80 library titles, one iPhone.

## Already done (for reference)

Library grid with unread badges, sort (4 options, remembered), unread-only filter and downloaded-only filter. Global search, and migration with chapter counts. Extension repos, install, updates and signature checks. Cloudflare solver.

Reader:
- webtoon and paged LTR/RTL modes, continuous chapters, per-series reading mode
- keep screen on, translation

Chapter list:
- download indicators, read/unread, mark previous
- search, unread filter, scanlator choice

Downloads: queue, background, offline. Library updates with progress, notifications, auto-download and skip-completed. History, and Updates grouped by day. Backups (Manako, `.tachibk`, Tachimanga `.tmb`, automatic). Statistics (basic). Incognito.

## P1: next to build

| # | Feature | What Mihon does | Size |
|---|---|---|---|
| 1 | **Smart update** | Skips titles that aren't due: it predicts each title's release interval from chapter dates and shows "next update ~in 3 days". Optional skips: unread chapters, not started, completed (done). | M |
| 2 | **Categories** | Create, rename and reorder categories. Library tabs per category, a default category, and "move to category" from the title page and multi-select. Update one category only. Categories are included in backups and `.tachibk`. | L |
| 3 | **Source search filters** | Each extension's filter list: genres, status, sort, type and so on, shown as a filter sheet in Browse. The bridge already reads `getFilterList()` but there's no UI for it. | M |
| 4 | **Extension / source settings** | The `ConfigurableSource` preference screen: image quality, language, mirror domain and similar options. Some sources need it to work well. | M |
| 5 | **Multi-select** | Long-press for selection mode in the library (mark read, download, move category, delete, migrate). Same in the chapter list, including range select, mark read/unread, bookmark, download and delete. | M |
| 6 | **Chapter bookmarks** | Bookmark a chapter, show only bookmarked chapters, keep bookmarks in backups. | S |
| 7 | **Reader page actions** | Long-press a page to save it to Photos, share it, copy it, or set it as the title's cover. | S |
| 8 | **Download ahead / delete after reading** | Automatically download the next N unread chapters while reading. Delete a chapter after reading it (option, also keeps the last N). Download only on Wi-Fi. | M |
| 9 | **History actions** | Clear all history, search history, delete all history for one title. Swipe-to-delete already exists. | S |
| 10 | **App lock + secure screen** | Face ID lock with a timeout, and hide content in the app switcher. | S |

## P2: worth having

| # | Feature | What Mihon does | Size |
|---|---|---|---|
| 11 | **Tracking** | AniList and MyAnimeList (plus Kitsu, MangaUpdates). Sign in with OAuth, sync chapters read, status and score. Tracker filters in the library. | L |
| 12 | **Library display options** | Compact grid, comfortable grid (title under the cover), list and cover-only. Badges for downloaded, language and source. A "continue reading" button on covers. | M |
| 13 | **More library sort/filters** | Sort by last read, latest chapter, chapter fetch date, total chapters. Filters for started, completed, bookmarked and tracked. Open a random title. | S |
| 14 | **Reader controls** | Tap zones (L-shape, Kindle, edge, off; invertible), side padding in webtoon mode, background colour, page number, zoom start position, crop borders, colour filter, brightness, greyscale, invert. | M |
| 15 | **Chapter list display** | Sort by source order, chapter number or upload date. Show the chapter name or "Chapter N". Make the choice the default for all titles. Remember sort and filter per title. | S |
| 16 | **Upcoming** | A calendar of expected releases for library titles, from the update intervals. Depends on #1. | M |
| 17 | **Local source** | Read CBZ/ZIP files and image folders from Files, with ComicInfo.xml metadata. | M |
| 18 | **Edit title info / custom cover** | Set a custom cover from Photos (Mihon) and edit the title and author (forks). | S |
| 19 | **Duplicate warning** | Warn when adding a title that's already in the library from another source, and offer to migrate. | S |
| 20 | **Statistics** | Mihon's statistics screen: titles, chapters read, read duration, per-tracker numbers. Needs reading time tracking. | S |

## P3: low value on iPhone, or later

- **Double-page spreads, split wide pages:** mostly for manga on tablets.
- **E-ink page flash, volume-key page turns:** volume keys aren't available to apps on iOS.
- **Advanced settings:** clear chapter/image cache, clear cookies, custom User-Agent, DNS-over-HTTPS, network logging, reset database. Cache and cookie clearing alone are small (S).
- **Themes:** Mihon's colour themes and pure-black AMOLED. The app follows the system colour scheme today.
- **Onboarding:** first-launch guide (storage, notifications, theme).
- **Download formats:** CBZ downloads and per-source download concurrency settings.
- **Mihon-only extras:** title notes and the relative date format option.

## From Mihon forks

Checked 2026-11-30 against the five forks on mihon.app/forks: TachiyomiSY, Komikku (SY + Mihon + extras), TachiyomiJ2K, Yōkai (J2K-based) and TachiyomiAZ (old design).
Skipped: adult-site features (E-Hentai, lewd filters), Android-only items (share sheet, app auto-update, hamburger UI) and visual redesigns.

| # | Feature | From | What it does | Size | Fits with |
|---|---|---|---|---|---|
| F1 | **Merge sources** | SY, Komikku | Combine one title from several sources into one entry. Chapters from all sources are shown together, so a missing chapter on one Arabic source is filled from another. | L | scanlator dedupe |
| F2 | **Webtoon autoscroll** | SY | Hands-free scrolling at an adjustable speed, with a pause on tap. | S | reader |
| F3 | **Auto webtoon detection** | SY | Switch to webtoon mode automatically when the pages are long strips. | S | reader |
| F4 | **Feed / Latest tab** | SY, Komikku | One feed of the latest titles or saved searches from several chosen sources, in an order you choose. | M | #3 |
| F5 | **Saved searches** | SY, Komikku | Save a query plus filters for each source and show them as chips in Browse. | S | #3 |
| F6 | **Recommendations** | SY, Komikku, AZ | "Similar titles" from the source website (Komikku) and from AniList/MAL (SY), shown on the title page. | M | #11 |
| F7 | **Dynamic categories** | J2K, SY, Yōkai | Group the library by source, status, tag, tracker or language without creating categories by hand. | M | #2 |
| F8 | **Hidden categories** | Komikku | Hide a category from the library tabs. | S | #2 |
| F9 | **Update preview + errors screen** | Komikku | Show which titles the next update will check, and a screen of failed titles with retry. Manako already has a failures sheet. | S | #1 |
| F10 | **Batch auto-migration** | J2K, SY | Migrate many titles at once: pick target sources in priority order and use the first match that has chapters. | M | migration |
| F11 | **Cover-tinted title page** | J2K, Komikku | Tint the title page and reader chrome with the cover's main colour. | S | polish |
| F12 | **Advanced library search** | SY | Exclude terms (`-tag`), exact phrases in quotes, and searching by tag, source or author. | S | #13 |
| F13 | **Smart reader background** | SY | Pick the background colour from each page's edges, so gaps between webtoon panels don't flash white or black. | S | #14 |
| F14 | **Updates grouped by title** | J2K, Komikku | Collapse several new chapters of one title into a single row in Updates. | S | Updates |
| F15 | **Cover in update notifications** | Komikku | New-chapter notifications include the title's cover. iOS supports this as a notification attachment. | S | notifications |
| F16 | **Two-way tracker sync** | Komikku | Pull progress from AniList/MAL back into the app, not just push. | S | #11 |
| F17 | **Home Screen quick actions** | J2K | J2K adds shortcuts to the latest chapters. On iOS this becomes app-icon quick actions or a "continue reading" widget. | S–M | — |
| F18 | **Delete downloads on remove, with undo** | J2K | Removing a title from the library also deletes its downloads, with an undo. | S | downloads |
| F19 | **Enable/disable repos** | Komikku | Turn an extension repo off without deleting it. | S | extensions |
| F20 | **Source icons on covers** | Komikku | Show the source and language icon on library covers. | S | #12 |

Fork picks worth doing early because they suit webtoon reading on Arabic sources: **F2 autoscroll**, **F3 auto webtoon**, **F13 smart background** (one small reader batch), **F5 saved searches** with #3, and **F1 merge sources** after categories.

## From Kenmei (kenmei.co, checked 2026-12-01)

Kenmei is a cross-site tracker; its Discovery page ranks titles by its own users. Manako has no server, so these use
AniList's free public API (no sign-in) instead.

| # | Feature | What it does | Size |
|---|---|---|---|
| K1 | **Discover tab** | Trending, most popular this month, highest rated and new releases from AniList, filterable to manhwa (Korean). Tapping a title searches it in your installed sources, then you add it from there. | M |
| K2 | **Alternative titles for search** | Look up a title's other names (Korean, English, romanised) on AniList and search every source with all of them. Arabic sources often list a series under another name; also helps migration and the duplicate warning (#19). | M |
| K3 | **Similar series** | "Similar series" on the title page from AniList recommendations (same idea as F6). | S |
| K4 | **Score and tags** | AniList score, tags and status on the title page; pairs with tracking (#11). | S |

All four share one AniList client, so build them together.

## Agreed order (owner, 2026-11-30)

1. **M4** translation quality. Done 2026-12-02 (DeepL online translation with Apple fallback, Korean line reader, eraser fixes, benchmark).
2. **Stability and performance pass, before any new feature.** Done 2026-11-30. The owner saw these problems:
   - the app lags while fetching new chapters (library refresh), and once crashed the phone
   - the reader sometimes lags while reading, bad enough that the owner switched to Tachimanga for daily reading
3. #1 smart update.
4. #3 + #4 + F5: source filters, source settings, saved searches.
5. #2 categories.
6. #5 + #6 + #9 + #20: multi-select, bookmarks, history actions, statistics.
7. #7 + #8: reader page actions, download ahead and delete after reading.
8. Reader batch: F2 autoscroll, F4 Feed tab, F13 smart background.
9. F1 merge sources.
10. Kenmei ideas K1–K4 (AniList: Discover, alternative titles, similar series, score and tags). Added 2026-12-01; the owner will place them in the order.
