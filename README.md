<div align="center">

<img src="docs/screenshots/icon.png" width="120" alt="Manako icon">

# Manako

**Manga, manhwa and webtoons on iPhone — with your Mihon extensions, translated into Arabic.**

<p>
<img src="https://img.shields.io/badge/iOS-26%2B-000000?logo=apple&logoColor=white" alt="iOS 26+">
<img src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white" alt="Swift 6">
<img src="https://img.shields.io/badge/SwiftUI-Liquid%20Glass-0A84FF" alt="SwiftUI">
<img src="https://img.shields.io/badge/Mihon-extensions-FF6B35" alt="Mihon extensions">
<img src="https://img.shields.io/badge/Translation-KO%20·%20EN%20·%20JA%20→%20AR-34C759" alt="Translation">
<img src="https://img.shields.io/badge/ProMotion-120%20Hz-AF52DE" alt="120 Hz">
<img src="https://img.shields.io/badge/License-GPL--3.0-blue" alt="GPL-3.0">
</p>

</div>

<br>

<table>
<tr>
<td align="center" width="25%"><img src="docs/screenshots/library.jpg" alt="Library"><br><sub><b>Library</b><br>categories, badges, filters</sub></td>
<td align="center" width="25%"><img src="docs/screenshots/discover.jpg" alt="Discover"><br><sub><b>Discover</b><br>trending on AniList</sub></td>
<td align="center" width="25%"><img src="docs/screenshots/title.jpg" alt="Title page"><br><sub><b>Title page</b><br>tinted with the cover</sub></td>
<td align="center" width="25%"><img src="docs/screenshots/translate.jpg" alt="Translated page"><br><sub><b>Reader</b><br>Korean → Arabic, in the bubble</sub></td>
</tr>
<tr>
<td align="center"><img src="docs/screenshots/updates.jpg" alt="Updates"><br><sub><b>Updates</b><br>grouped by title</sub></td>
<td align="center"><img src="docs/screenshots/upcoming.jpg" alt="Upcoming"><br><sub><b>Upcoming</b><br>release calendar</sub></td>
<td align="center"><img src="docs/screenshots/more.jpg" alt="More"><br><sub><b>More</b><br>settings, stats, backups</sub></td>
<td align="center" valign="middle"><b>🇸🇦 🇰🇷 🇯🇵 🇬🇧</b><br><br><sub>Arabic, Korean, Japanese and English sources side by side.<br><br><i>Screenshots: Simulator with the demo source; the translated page is from an iPhone 16 Pro Max.</i></sub></td>
</tr>
</table>

## ✨ Highlights

<table>
<tr>
<td width="33%" valign="top">

### 🧩 Your Mihon extensions
Mihon/Tachiyomi extensions run in a JVM embedded in the app — the same sources you use on Android, with their settings, filters and Cloudflare handling.

</td>
<td width="33%" valign="top">

### 🌍 Read in Arabic
Bubbles are found, read, erased and refilled with Arabic set in the bubble's shape. DeepL or Apple's on-device translation, a glossary per series.

</td>
<td width="33%" valign="top">

### 🚀 Smooth and fast
120 Hz scrolling, covers and pages cached on disk like Mihon, pages translated before you reach them.

</td>
</tr>
<tr>
<td valign="top">

### 🔗 Merge sources
One title fed by several sources: a chapter missing on one Arabic site comes from another.

</td>
<td valign="top">

### 📅 Smart updates
Learns how often each title gets chapters, checks only what's due, and shows upcoming releases on a calendar.

</td>
<td valign="top">

### 🔎 Finds it anywhere
Global search across every source, Arabic first, with chapter counts — and AniList's other names when a site lists a series under a different title.

</td>
</tr>
</table>

## 📚 Features

<details open>
<summary><b>Sources and browsing</b></summary>

- Install extensions from repos (signature-checked) and change each one's settings: mirror, image quality and more.
- HikariManga-format JS scrapers in WKWebView, alongside the extensions.
- Browse by language with pinned and last-used sources; Latest, Popular, search filters and saved searches.
- **Feed:** Latest, Popular or saved-search rows from the sources you choose, in your order.
- **Global search** in your language order (Arabic, English, Korean, Japanese by default), with chapter-count badges; results stay when you come back.
- **Migrate** one title or many at once, with reading progress; **merge** several sources into one title.
- Built-in Cloudflare solver.

</details>

<details open>
<summary><b>Library</b></summary>

- Categories with tabs, a default category, multi-select (read, download, categories, migrate, remove).
- Filters, eight sorts, compact grid / comfortable grid / list, unread and download badges, continue button.
- Smart update in the background, with optional skips; **Updates** grouped by title and an **Upcoming** calendar.
- Duplicate warning when you add a title you already have from another source.
- Removing a title clears its downloads, with Undo.

</details>

<details open>
<summary><b>Title page</b></summary>

- AniList score, tags and similar series — plus the similar series *this source* has, ready to read.
- Chapter list by number, upload date or source order; names or "Chapter N"; filters, search, bookmarks, range select, swipe actions you choose.
- Edit the title's info, pick a cover from Photos or a page; the page takes the cover's colour.

</details>

<details open>
<summary><b>Reader</b></summary>

- Vertical webtoon strip that flows into the next chapter, or paged right-to-left / left-to-right.
- Autoscroll, page number, side padding, smart background, skip read or duplicate chapters, swipe back from the edge.
- Long-press a page to share, save, copy or set it as the cover.
- Download ahead while reading, delete after reading; downloads keep going in the background.

</details>

<details open>
<summary><b>Translation</b></summary>

- Text and bubble detection, Apple Vision OCR with a manga model for Japanese and a PaddleOCR Korean reader for unsure lines.
- Erasing by colour fill or an inpainting model for text on art.
- DeepL (your free API key, kept in the Keychain) or Apple's on-device Translation.
- Arabic typeset inside each bubble; pages ahead translated in advance; per-series glossary.

</details>

<details open>
<summary><b>Everything else</b></summary>

- Backups in Manako's format, Mihon/Tachiyomi `.tachibk` and Tachimanga import; automatic backups.
- Statistics, history with search, Face ID lock and secure screen, storage and cache controls, date and time formats, concurrent downloads.

</details>

## 🛠 For developers

Requires iOS 26 and an arm64 iPhone or iPad. The extension runtime is linked for devices only, so Mihon extensions don't run in the Simulator.

<details>
<summary><b>🔨 Build</b></summary>

1. Install [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`) and Xcode 27.
2. Generate the Core ML models (they are not in the repository; see below).
3. Copy `Config/Local.example.xcconfig` to `Config/Local.xcconfig` and set your team ID and an app ID (git ignores it), then run:

```bash
xcodegen generate
xcodebuild -project Manako.xcodeproj -scheme Manako -configuration Debug \
  -destination 'id=<device id>' -allowProvisioningUpdates build
xcrun devicectl device install app --device <device id> \
  ~/Library/Developer/Xcode/DerivedData/Manako-*/Build/Products/Debug-iphoneos/Manako.app
```

`Manako.xcodeproj` is generated: edit `project.yml`, not the project. The build requirements of the embedded JVM are listed in [`Vendor/README.md`](Vendor/README.md).

</details>

<details>
<summary><b>🧠 Models</b></summary>

The app expects these packages in `Resources/Models/`. They are too large for git (50–100 MB each); create them with the scripts in `Tools/` (Python 3.12 with `torch`, `transformers` and `coremltools` 9).

| Package | Source | Licence | Script |
|---|---|---|---|
| `ComicTextDetector.mlpackage` | [ogkalu/comic-text-and-bubble-detector](https://huggingface.co/ogkalu/comic-text-and-bubble-detector) | Apache-2.0 | `Tools/convert_detector.py` (expects the Hugging Face model in `hf_model/`) |
| `MangaInpainter.mlpackage` | [anime-manga-big-lama.pt](https://github.com/Sanster/models/releases/tag/AnimeMangaInpainting) | LaMa is Apache-2.0; terms of the fine-tune not stated | `Tools/convert_inpainter.py`, then copy `MangaLaMa512_fp16.mlpackage` |
| `MangaOCREncoder.mlpackage`, `MangaOCRDecoder.mlpackage` | [kha-white/manga-ocr-base](https://huggingface.co/kha-white/manga-ocr-base) | Apache-2.0 | `Tools/convert_manga_ocr.py`; the app uses the 8-bit encoder and the fp16 decoder |
| `KoreanOCR.mlpackage` | PaddleOCR PP-OCRv5 Korean recogniser | Apache-2.0 | `Tools/korean_ocr/`; `KoreanOCRVocab.txt` is in the repository |

`Resources/Models/MangaOCRVocab.txt` is in the repository. Conversion details and the accuracy checks behind each choice are in [`Resources/Models/NOTICE.md`](Resources/Models/NOTICE.md).

Without the inpainter or the OCR models the app still runs: text on art falls back to a plate, and Japanese and Korean use Apple Vision alone.

</details>

<details>
<summary><b>🗂 Layout</b></summary>

| Path | Contents |
|---|---|
| `Sources/Features/` | Screens: Library, Browse, Updates, title page, Reader, More |
| `Sources/Features/Reader/` | Reader (webtoon and paged), page loading, autoscroll, page actions |
| `Sources/Discover/` | AniList: Discover tab, title matching, similar series |
| `Sources/Models/` | SwiftData models, library counts, merging, read marking |
| `Sources/Images/` | Image pipeline and disk caches |
| `Sources/Downloads/` | Download queue, library updates |
| `Sources/Backup/` | Backups (Manako, .tachibk, Tachimanga) |
| `Sources/Translation/` | Detection, OCR, erasing, inpainting, translation queue, Arabic typesetting |
| `Sources/SourceEngine/` | Extension runtime bridge, JS scrapers, source routing |
| `Sources/JVM/`, `JavaBridge/`, `Vendor/` | Embedded JVM and the Java side of the bridge |
| `Resources/` | Fonts (SIL OFL), bundled sources, models |
| `Tools/` | Model converters, offline eraser benchmark |



</details>

<details>
<summary><b>🧪 Debug hooks</b></summary>

Debug builds accept launch arguments for headless checks, for example `-ManakoScrollBench <extension package> <0|1>` (scroll smoothness, translation off/on), `-ManakoBench <package:lang,…> <pages>` (translation benchmark), `-ManakoDownloadTest <package>`, `-ManakoMergeCheck`, and for screenshots `-ManakoDemoLibrary`, `-ManakoTab <tab>` and `-ManakoPush <manga|upcoming>`. Pass them after `--` with `devicectl device process launch`. See `Sources/App/DebugHooks.swift`.

</details>

<details>
<summary><b>📲 Staying installed with a free Apple ID</b></summary>

Free provisioning profiles last 7 days. `Tools/resign.sh` checks the installed build and, when fewer than 2.5 days
are left, fetches a fresh profile, rebuilds and reinstalls over Wi-Fi (same bundle ID, so the library is kept).
To run it automatically every 6 hours (the Mac must be awake, the iPhone on the same Wi-Fi):

```bash
sed -e "s#__MANAKO_DIR__#$PWD#" -e "s#__HOME__#$HOME#" Tools/com.manako.resign.plist > ~/Library/LaunchAgents/com.manako.resign.plist
launchctl load ~/Library/LaunchAgents/com.manako.resign.plist
```

Log: `~/Library/Logs/manako-resign.log`. `FORCE=1 Tools/resign.sh` renews immediately.

</details>

## 📄 Licence

Manako is free software under the [GNU General Public License v3.0](LICENSE). Bundled third-party parts (OpenJDK, the Suwayomi extension runtime, fonts, models) keep their own licences: see [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).

Manako doesn't host or provide any content. It reads what the extensions and sources you add make available; respect the rights of creators and publishers.
