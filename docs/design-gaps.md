# Design gaps and decisions

Every place the spec (`specs/design/unfurl/project/`) is silent, ambiguous or in conflict with
the build prompt, what was done, and which Mull file it follows.

| # | Phase | Gap | What we did | Followed |
|---|---|---|---|---|
| 1 | 0 | The prompt points at `specs/design/HANDOFF.md`; the bundle puts it at `specs/design/unfurl/project/specs/design/HANDOFF.md`. | Read it there. | — |
| 2 | 0 | The prompt says an ochre seed fallback; HANDOFF decides on Saffron. | Saffron (visual: spec wins). Ochre and Turmeric are not shipped: no screen offers a choice, and unread tokens are deleted. | `unfurl-tokens.js` |
| 3 | 0 | No board shows app appearance controls (light/dark/system, true black, wallpaper colours). The prompt's theme cache needs them. | `AppSettings` holds mode (system), AMOLED (off) and dynamic colour (on). Settings › Appearance › Theme opens Mull's Theme page: Light/Dark/System, True black while dark is active, From your wallpaper, and a preview card. | Mull `theme_screen.dart` |
| 4 | 0 | The pill sits 22dp above the frame edge on the boards; a phone with three-button navigation puts its buttons there. | `bottom = max(22, viewPadding.bottom)`. | Headshorts deviation table |
| 5 | 0 | Home's title is "Good afternoon" on every board. | Follows the clock: morning before 12, afternoon to 17, evening otherwise. | — |
| 6 | 0 | No collapsed header is drawn. | Mull's: title steps to `screenTitle`, bar takes `surface` over a `divider` hairline after 24px of scroll. | Mull `app_header.dart` |
| 7 | 0 | Pill hides on scroll? Tab change by horizontal fling? Boards are silent. | Both kept as Mull ships them (hide past 24px down, return on any up; a fling over 240 px/s moves one tab). | Mull `nav_shell.dart` |
| 8 | 0 | The boards render mono as Noto Sans Mono; the token doc says platform monospace. | Platform monospace. | Mull `typography.dart` |
| 9 | 0 | Selected filter chips: A3 shows a check before "PDF", A2 and A6 (`chip()`) do not. | No check; only the "Include subfolders" toggle carries an icon. | Board 2 `chip()` |
| 10 | 0 | Overflow menu, sheet, icon button and group container differ from Mull (52dp pill rows at 15px with no shadow; sheets on `surfaceContainer` with a top outline, no close button, the `scrim` token; 44dp icon disc; radius 20 groups). | Board values used. | Boards 2 and 3 |
| 11 | 0 | Reduced motion: the token doc says springs go linear at 120ms; Mull's helper uses the 90ms fade for everything. | Mull's single helper (`Motion.of`). | Mull `tokens.dart` |
| 12 | 0 | Launcher and splash icon: concept 1d is "a direction sketch, not final artwork". | Concept 1d as drawn on board 1 (§7), in Saffron light: adaptive vector, a monochrome layer for themed icons, legacy PNGs and a 512px store icon, all from `tool/`. The splash shows the same icon on the cached surface. Final artwork can replace the generator's shapes. | Board 1 §7 |
| 13 | 0 | Placeholders: Home and Library bodies, and the Settings, Folders, About and Licences pages are frames only. | Filled. About, Permissions and Privacy follow Mull's pages (header mark, version, feedback, "Made with ❤ in India"). | Mull `about_screen.dart` |
| 14 | 7 | "First launch hides the nav pill; it fades in after the first file opens." With a folder added and nothing opened, Home pointed at a Library the user could not reach. | The pill also appears once any folder is added. | HANDOFF deviations |
| 15 | 7 | Home with a folder but nothing read yet is not drawn. | An "In your library" shelf of unopened books (cover tiles, as Recent books) until Recent books has entries. | Board 2 A1 shelf |
| 16 | 7 | Page turn (Slide, Fade, None) is not in the reading settings sheet on board 3. | It lives in Settings › Reading defaults. | Board 2 Settings |
| 17 | 7 | The middle margin option reads "Margins" on board 3. | Kept as drawn. | Board 3 |
| 18 | 7 | "Some layout may be simplified" (R5) is drawn under the top bar with the chrome shown. | It rides with the chrome: under the top bar, shown and hidden with it, never over the text while reading; closing it is remembered per document. | Board 3 R5 |
| 19 | 7 | The opening state is drawn for a file; heavy work (PDF to Reader mode, a long EPUB) isn't. | The same `OpeningCard` with a label ("Preparing Reader mode") and a determinate track (pages read, then layout). It appears only past the 250 ms threshold and cross-fades into the content. | Board 4 opening state |
| 20 | 7 | The unfurl's Set phase is a cross-fade on board 1; two text layers showing through each other looked muddy on device. | The reader unrolls opaque (a 60 ms fade as the roll starts) over the lifting page, which keeps fading beneath. Timings unchanged. | Board 1 §6 |
| 21 | 7 | Hyphenation: the boards hyphenate; Flutter breaks at a soft hyphen but draws nothing. | The engine draws the hyphen, hanging into the margin as in hand-set books. | — |
| 22 | 7 | Arriving content (tiles, rows, Home sections, selection toolbar) has no motion on the boards. | `Reveal`: a 220 ms fade with an 8dp rise and 0.98 to 1 scale, staggered 28 ms per tile up to 8; covers fade in over their placeholder as they decode. A plain fade under reduced motion. | Board 1 motion (decelerate) |
| 23 | 7 | Library tiles: board A2 shows cover, track, meta and path on every book. | The track shows on every book tile (empty when new); rows are sized to the tile (18dp row gap). | Board 2 A2 |
| 24 | 7 | DOCX in Reader mode: no rule for where sections break. | A new section at each top-level heading once the current one has body text, so a title never sits alone on its page. | — |
| 25 | 7 | Back in the reader: the boards don't say what system back does with the chrome shown. | Back closes a selection or search first, then leaves the book; the top bar's arrow always leaves. | Kindle, Mull's back rule |
| 26 | 7 | Read aloud sentence boundaries. | Sentences end at . ! ? … plus closing quotes, except after titles (Mr., Mrs., Dr. …) and initials. | — |
| 27 | 7 | Define in Mull (R9) asks for a lookup provider "to be agreed with Mull". | Mull already exports `PROCESS_TEXT` and `DEFINE`; Unfurl sends `PROCESS_TEXT` (read-only) to `com.grs.dictionary` and Mull shows its sheet over the book. Not installed: the Play Store pitch. See `docs/mull-integration.md`. | Mull manifest |
| 28 | 7 | Count wording: "1 readable files". | `readableFiles(n)` pluralises everywhere. | — |
| 29 | 7 | Welcome (A0) pins its actions as a stacked column at the bottom of each page, and puts Skip in the header. | Changed at the owner's request: the page content (and the Download note) scrolls; one action row stays put beneath all four pages, the quiet action (Skip, Skip for now, Go to Home) as a borderless text button on the left and the main action on the right. Labels swap with a sequenced fade-and-rise. "Add another folder" moves into page 4's content. | Owner, 3 Oct 2026 |
| 30 | 7 | Spreadsheets (V3): the board freezes the first row and first column. | No frozen first column: the row numbers already anchor each row (owner's request). The first row stays frozen. | Owner, 3 Oct 2026 |
| 31 | 7 | PDF Reader mode: figures and tables aren't drawn on board 3. | Found on the page (drawn ink that isn't text, and text laid out in a grid), kept as sharp crops in the reflow in reading order; their text leaves the flow. Symbol-font bullets become list items. | — |
| 32 | 7 | PDF recolour (dark themes) kept pictures by 16px tiles, so a chart's flat white ground was inverted in patches. | Each picture keeps its whole bounding box in its own colours. | — |

## v2

| # | Item | Gap | What we did | Followed |
|---|---|---|---|---|
| v2-1 | V2-EXPLORER X5 | Paging: the board requests pages of 60 when within two screens of the end; the v2 prompt says a first page of about 100, then about 300. | The native side sorts a full snapshot first (folders first needs every entry's type), so pages are pushed: 60 first (the board's page), then 300 at a time in the background. The loading row shows "Loading more · n of N" until all have arrived. | Board 5 X5 |
| v2-2 | V2-EXPLORER | The prompt asks for listings over an EventChannel; an EventChannel carries one stream at a time. | One long-lived EventChannel carries every listing's events, tagged with a listing id; start and cancel are method calls. A new folder can open before the last one's cancel arrives. | — |
| v2-3 | V2-EXPLORER | Quick access paths. | Downloads: Download. Documents: Documents. WhatsApp Documents: Android/media/com.whatsapp/WhatsApp/Media/WhatsApp Documents, else WhatsApp/Media/WhatsApp Documents. Telegram: Android/media/org.telegram.messenger/Telegram/Telegram Documents, else Download/Telegram, Telegram/Telegram Documents, Telegram. Bluetooth: Download/Bluetooth, else Bluetooth. Screenshots: Pictures/Screenshots, else DCIM/Screenshots. Only existing ones show. | Board 5 X3 note |
| v2-4 | V2-ICON | The board recommends concept A; the owner chose C ("Bookmarked U"). | Concept C, from `unfurl-icon-v2.js`. | Owner, 3 Oct 2026 |
| v2-5 | V2-ICON | The icon README gives a light/dark splash (dark: app surface behind an icon background); the owner asked for a splash like PostPurush. | PostPurush's: the icon's pale tint (#F8E5C7) fills the whole splash in light and dark, with the glyph alone at its centre. | Owner, 3 Oct 2026; PostPurush |
| v2-6 | V2-FILES-TAB | v1 hides the nav pill on first launch until a file is opened or a folder added; with all-files access Files has the whole phone to show. | The pill also shows once all-files access is granted. | — |
| v2-7 | V2-EXPLORER | The board has no state for a folder that no longer exists (a pinned or recent path deleted elsewhere). | The "unreadable" layout with "This folder is gone" and Try again; Back returns to its parent. | Board 5 X6 pattern |
| v2-8 | V2-EXPLORER | Board 5 shows the "added" confirmation as a bottom snackbar; the app's snackbar is Mull's top one. | Kept Mull's top snackbar everywhere, so the app has one. | Mull |
| v2-9 | V2-EXPLORER | Quick access card height is not given for two-line names at large font. | 128 wide, list 104 tall; the name wraps to two lines and ellipsises after. | — |
| v2-10 | V2-03 | The board doesn't say where a drag must reach to complete a Curl or Cover turn. | Half a page width of finger travel, or a fling over 300 dp/s; the curl's corner travels twice as far as the finger. Tap zones and volume keys play the whole turn from the bottom corner. | — |
| v2-11 | A5 About | Board 2 A5 About is the mark, version and a "Private by design" card; the owner asked for Mull's About. | Mull's structure: the mark (V2-ICON), a note from the developer, four "What it stands for" tiles (Offline carries the V2-04 line), "What it is", Version, Legal, The developer. More follows Mull's groups too (Permissions joins About Unfurl). | Owner, 3 Oct 2026; Mull |
| v2-12 | V2-01 | Board 3's PDF "Page settings" frame keeps the brightness icon while R7's Reading settings frame gives it a text label. | As drawn: "Brightness" in Reading settings, the icon in Page settings. | Board 3 |
| v2-13 | Touch targets | The boards draw 44dp nav tabs, 40dp segments in a 4dp track and 44dp font chips; the standing rule is 48dp. | Visuals unchanged; the pill's and track's padding is part of each control's hit area (56dp nav, 48dp segments). Font chips take 2dp above and below, so that row is 4dp taller than drawn; line-spacing and align segments are 48dp wide, not 44. | Standing rule |
| v2-14 | V2-EXPLORER | Folder row meta is drawn only as "n files · m readable"; a folder holding only folders would read "0 files · No readable files". | It reads "n folders" instead (hidden ones not counted). | — |
| v2-15 | V2-EXPLORER | Board 5 shows real covers on EPUB tiles in Files but no rule for when a file's cover is known. | A visible PDF or EPUB tile is fingerprinted in the background (one at a time, newest first); if Unfurl already has its cover or progress, the tile shows them. Quick access counts files, not folders, matching the picker's "142 files". Recent folders deleted from internal storage drop off the list. | Board 5 X3, X4 |
| v2-16 | V2-EXPLORER | Board 5 sets "No readable files" folder meta in italics. | Plain mono, as everywhere else (owner, 4 Oct 2026). | Owner |
| v2-17 | V2-EXPLORER | "Go to folder" (A6) is a flat list of the path. | A tree, as file managers draw it: each level one step in, joined by a connector. A path deeper than five shows its root, "n more folders" (tap to show all) and the last three; the indent stops growing after eight levels. | Owner, 4 Oct 2026 |
| v2-18 | A5 Settings | Board 2 A5 shows Reading defaults as Theme, Font, Page turn and two switches. | A "Reader" section with every Reading settings control (same widgets as the sheet): theme, font, text size, line spacing, margins, align, layout, page turn, hyphenation, brightness, keep screen on, volume keys. | Owner, 4 Oct 2026 |
| v2-19 | A5 Theme | The HANDOFF fixes one family, Saffron, plus wallpaper colour. | Settings › Theme also offers Mull's sixteen families as Mull's family grid, Saffron first and default; picking one turns wallpaper colour off. | Owner, 4 Oct 2026; Mull |
| v2-20 | A5 More | Board copy for the Mull card is "An offline dictionary for collecting words worth keeping."; the build had a longer line that wrapped to five. | Board copy. The Permissions row has no value, so its title never wraps. | Board 2 |
| v2-21 | V4 PPTX | Board 4 gives PPTX a Reader mode (the outline). | Slides only: no Page/Reader toggle, so no highlights or read aloud in decks. Set in the registry (`Formats.pptx`), so the toggle can come back in one line. | Owner, 4 Oct 2026 |
| v2-22 | A5 Settings | Board 2 A5 puts Reading defaults inline and Appearance last. | Appearance first, with two rows: Theme (the app) and Reader (its own page, every reading control). The sheet's and page's "THEME" header reads "READER COLOURS". More drops its Folders row (Settings › Library has it). | Owner, 4 Oct 2026 |
| v2-23 | R9 Selection toolbar | Board 3 R9 draws one row of icons (Copy, four colours, Note, Read aloud, Mull). | Two rows, as Kindle's: the four colours on top, then labelled actions (Copy, Note, Listen, Define), each its icon over its name. Above the selection it is pinned by its bottom edge, so a larger text size can't push it onto the words. | Owner, 4 Oct 2026 |

## v3

| # | Item | Gap | What we did | Followed |
|---|---|---|---|---|
| v3-1 | V3-INSIGHTS | The v3 More frames draw Insights above a five-row "Settings" list (Appearance, Reading, Controls, Library and files, About); the changelog only says the card "sits at the top of More, above Settings". | The INSIGHTS section and card go on top; v2's groups stay below (Settings, About Unfurl, the Mull card), so Privacy, Permissions and Licences keep their rows. | Changelog text |
| v3-2 | V3-FORMATS | v2's Library chips had Unread and Finished; the v3 chip row is format families only. | Family chips as specified (hidden with one family); Unread and Finished move into the Library's sort menu as "Show: All / Unread / Finished". | Board 6 V3 |
| v3-3 | V3-FORMATS | Board 6 tiles show the file name under each cover; v2's Library tiles show cover, progress, state and folder. | v2 tiles kept; the badge, issue badge and comic meta ("#14 · 30%", "No metadata") added as drawn. | v2 board 2 |
| v3-4 | V3-FORMATS | The Files row frame shows "Protected (DRM)" with a lock tile; DRM is only known once a file has been read. | Shown wherever the index has read the file (Library, picked folders); a path listing in Files learns it on open. | — |
| v3-5 | V3-FORMATS | Device-wide discovery and HTML. | "Find books across this device" looks for every book family except HTML, which would list every saved web page and app help file on the phone. HTML in added folders is listed. | — |
| v3-6 | V3-FORMATS | The unsupported-variant frame's copy is Topaz-specific. | The same layout with copy for each cause: Topaz, KFX, RAR 5 and other archive variants. | Board 6 V3 |
| v3-7 | V3-COMICS | Board 6 draws option tiles on a `surface` sheet; Unfurl's v1/v2 reader sheets are `surfaceContainer` (v1 gap 10). | v3 sheets are `surface`, tiles `surfaceContainer`, as drawn (decision 35). | Board 6 `opt` |
| v3-8 | V3-COMICS | Zoom is specified for comics generally; webtoon is one continuous column. | Pinch and double-tap zoom in Single and Two-page; webtoon scrolls at fit width without zoom. | — |
| v3-9 | V3-COMICS | Where the Bookmarks sheet opens from isn't drawn. | The top bar's bookmark toggles the current page; the overflow menu opens Bookmarks. | Reader overflow |
| v3-10 | V3-INSIGHTS | Board 6 sets Insights modules 16dp from the edge; Unfurl's `AppScaffold` (every pushed page) uses 20. | `AppScaffold`, so Insights lines up with Settings and About. | Shared widgets rule |
| v3-11 | V3-BOOK-INSIGHTS | Home cards on board 6 carry an overflow button; v2's Home has none. | Long-press a book on Home for its menu (Open, Share file, Insights), as Library tiles already do. | Library long-press |
| v3-12 | V3-BOOK-INSIGHTS | The v2 Library book menu is a sheet (Book info, Mark as finished, Remove), not the drawn popup. | "Insights" goes in that sheet after Book info. Reader overflows put it third (after Book info and Export highlights or Share). | Changelog |
| v3-13 | V3-INSIGHTS | Stat and key-value tiles are `surfaceContainer` on a `surface` sheet; v1/v2 reader sheets are `surfaceContainer`. | v3 sheets use `surface` as drawn, so tiles keep the spec tone everywhere (decision 35). | Board 6 |
| v3-14 | V3-BOOK-INSIGHTS | "Progress · chapter 38 of 61" needs a chapter count the index doesn't hold for every format. | The sub-line is the place last read as the reader saves it ("Chapter 34", "Page 12 of 40"). | — |
| v3-15 | V3-HIGHLIGHT-CARDS | The background source segments read "Reading themes / Accent / Book cover"; the first ellipsised at 411dp in the shared `SegmentedToggle`. | "Theme / Accent / Book cover" (owner, 4 Oct 2026), which fits. | Owner |
| v3-16 | V3-HIGHLIGHT-CARDS | v2's highlight tap opened the note sheet directly; board 6 draws a tap menu. | The tap menu (Add or Edit note, Change colour, Copy, Share as card, Delete highlight); Change colour opens a second short menu of the four colours. | Board 6 V5 |
| v3-17 | V3-HIGHLIGHT-CARDS | The selection toolbar's Listen button and board 6's More. | More replaces Listen in the toolbar; "Read aloud from here" moves into More with Share as card and Search in book. | Board 6 V5 |
| v3-18 | V3-HIGHLIGHT-CARDS | Notes items had no overflow in v2. | A ⋮ on each highlight row: Go to page, Add or Edit note, Copy, Share as card, Delete. | Board 6 V5 |
| v3-19 | V3-COMFORT | One frame draws the read-aloud mini player on Home. | Read aloud is per reader (v2), so the mini player and its time-left chip stay in the reader. | v2 |
| v3-20 | V3-COMFORT | Settings › Controls also lists Tap zones and Swipe to turn pages, which Unfurl doesn't have as settings. | Only the volume button rows and the read-aloud note. | — |
| v3-21 | V3-COMFORT | No entry point for auto-scroll is drawn. | Reader, PDF and comics overflows open the Reading sheet (decision 36). | Board 6 V6 |
| v3-22 | V3-TABLET | Insights and Settings landscape frames draw the rail beside them. | Pushed pages cover the rail as they cover the pill on phones; moving them inside the More branch would keep the pill on phone sub-pages, a v2 behaviour change. | Board 6 V7 |
| v3-23 | V3-TABLET | No tablet frames for welcome, empty states or the selection toolbar. | Centred at 720dp; the toolbar keeps its phone width over the selection (decision 42). | — |
| v3-24 | V3-TABLET | Board 6 draws Home with Recently added. | Home keeps its v2 sections (Continue reading, Recent files, In your library) laid out as grid rows. | Board 6 V7 |
| v3-25 | Fixes, Nov 2026 | Text selection in the PDF page view and Reader mode's scroll layout: no handles are drawn for them (the boards were not in the checkout these fixes were made in). | Android's model: long press takes the word, dragging extends it either way, then the paged reader's teardrop handles (`SelectionHandle`, 18dp drop, 48dp target, the theme's `handle` colour) on both ends; the toolbar steps aside while dragging and follows the selection as it scrolls. | Reader paged handles |
| v3-26 | Fixes, Nov 2026 | Dark mode recoloured PDF pages by default, and photo detection left mixed light and dark patches. | Page view keeps the file's own colours (PDF and DOCX); "Recolour pages" stays as an opt-in, off. Reader mode keeps the reading theme. Check against the boards. | User decision |
| v3-27 | Theme | HANDOFF turns dynamic colour on by default. | Owner's call (8 October 2026): off by default, so a new install shows Saffron; wallpaper colour is one switch away in Settings › Theme. | — |
| v3-28 | Welcome | Board 2 draws page 1 as tile, title and body at the top, with the rest of the page empty. | Page 1 is centred, text included (owner's request); pages 2 to 4 keep the board's layout. | Board 2 A0 |
| v3-29 | Tiles | Board 2 draws non-book tiles as the extension set large with a small glyph, and book tiles with an outlined mono badge. | Owner (2 Nov 2026): one `FormatTile` for every file: its preview filling the tile (cover, first page, image) or the format's glyph large in the centre; the extension badge top-left on `primary`, a step bigger (10.5). Typographic covers stay for rows, sheets and the reader. | Owner |
| v3-30 | Library | Board 6 lists only books in Library, chips for book families. | Owner (2 Nov 2026): Library lists every file Unfurl opens, with the folder screen's type chips (no Include subfolders); PDF is selected by default and All shows everything. The folder row shows on any type chip. | Owner |
| v3-31 | Theme | Board 1's Theme page has mode, true black (dark only) and the families. | Owner (2 Nov 2026): Kuber's Theme page. Expressive colours (off: one neutral grey ramp), Pure black always shown and dimmed in Light, families previewed under the switches, wallpaper row; the same controls are a welcome page ("Make it yours"). Kuber's Signature blue joins the families as "Kuber". | Owner |
| v3-32 | Search | Board 2 puts a search field under the Library and folder headers, and a grid/list button in the header. | Owner (2 Nov 2026): Kuber's Accounts header. A search button beside the overflow grows into a search pill from the trailing edge (`HeaderSearch`); View: Grid / List moved into the overflow menu. | Owner |
| v3-33 | Reading settings | Board 3 puts Reset in the sheet header, Layout (Paged / Scroll) in the Page card and Page turn above it, and labels text size "A A". | Owner (2 Nov 2026): Kuber's sheet header (title, close button, pinned) on Reading settings, Page settings and Contents; Layout is its own Paged / Continuous group; Page turn sits last and opens or closes with Layout (`ShowHide`); "Reset to defaults" is a button at the bottom; −A and +A press in. | Owner |
| v3-34 | Controls | `SegmentedToggle` cut labels off at large system text and swapped the selection without motion. | A thumb slides to the option picked; when a label won't fit its share, the options wrap onto rows at their own widths (48dp targets kept). | Owner |
| v3-35 | Read aloud | Board 3 starts read aloud straight from the headphones button. | Owner (2 Nov 2026): a sheet asks first (headphones on, or somewhere quiet); a running read aloud doesn't ask again. | Owner |
| v3-36 | Viewer chrome | The Page / Reader toggle is neutral on the boards. | Owner (2 Nov 2026): accent (`primary` thumb on `primaryContainer`), long-press tooltips, and "Open in Reader mode" first in the page view's overflow. Tapping the active nav tab scrolls it to the top (Kuber's). | Owner |
| v3-37 | App polish, Nov 2026 | `SegmentedToggle` is a thumb sliding on a track (v3-34). | Owner's app polish prompt (Kuber 7.0.0): Kuber's button group. Separate pills, selected 12 dp corners on `primary`, unselected full pills; the shape morphs on selection, and the pressed pill widens while its neighbours squeeze. The wrap fallback is kept. | Owner |
| v3-38 | App polish, Nov 2026 | Each nav item fades its own fill in and out. | Kuber's nav: one indicator slides with a slight stretch (two edge springs); the label weight moves 500 to 700; a light tick on a tab change. | Owner |
| v3-39 | App polish, Nov 2026 | Chips are full pills in both states. | Kuber's shape rule: a selected chip has 12 dp corners, an unselected chip is a full pill; it morphs on a spring (a fade at Subtle). | Owner |
| v3-40 | App polish, Nov 2026 | The screen header is a fixed bar that only restyles past 24 px. | Kuber's floating header: past 32 dp it becomes a pill near the top (back at 8 dp); Settings › Theme has Floating header (on) and Show the pill (Always, When scrolling up, When scrolling stops). With Floating header off, headers scroll away with the content. | Owner |
| v3-41 | App polish, Nov 2026 | No Motion or Haptics setting; a theme change cross-fades. | Settings › Theme adds Motion (Auto, Expressive, Subtle, Off) and Haptics (off by default); a theme change is revealed in a circle from the tap (Kuber's). | Owner |

## Pass 2 of the polish (November 2026, Kuber's components)

The boards are replaced where the owner asked for Kuber's behaviour (`specs/app-polish-2/decisions.md`):

- Buttons are 56 or 40 dp (the boards' 52, 48 and 44 snap to them); chips are 32 dp in a 48 dp hit region, outlined
  when not selected; search fields are 48 dp.
- Menus are one panel with 12 dp rows, a check on the selected row and an icon on every row.
- Settings and More rows have a 40 dp icon tile and a description under the title; no value on the right.
- Welcome is three short pages and one setup page (Light, Dark or System, and a folder); the colour families are on
  Settings › Theme only.
- Tabs slide as whole pages; the search bar becomes the pill when scrolled; no Motion setting.
- Line spacing and Align are selected in the accent, as every single choice.
- A recent file that can't be opened has three states (board 4 had one): not allowed in its folder, open it again from
  the app that sent it, and not there anymore.

## Reading fix pass (December 2026)

- Reader mode's bottom bar (owner, 6 Dec 2026): with pages (a PDF in Reader mode, slides) the line over the scrubber
  reads "Page 201 of 276 · 72%" (tap for Go to) and "Chapter 55" on the right; "P." and "Ch." only when the long
  forms don't fit. Formats
  without pages keep "Chapter 55 of 74" and the percent. Less padding above the line and none below the icons.
  The percent counts pages, as Page view does. A screen's page is the first PDF page that starts on it.
- "Go to" (page or percent) is the app's bottom sheet, shared by the reader and PDF Page view.
- The "Go back to page N" button points the way back: arrow on the left for an earlier page, after the label for a
  later one. The search bar fades and slides in and out.
- Reading settings (owner, 6 Dec 2026): every group has a title (Page, Screen, Text; the PDF sheet: Scrolling, Screen,
  Pages). Page is first: a Layout row (Paged or Continuous, opens a choice sheet) and Page turn, which stays in
  Continuous but dimmed, reading "Only in Paged mode". Screen holds Brightness, Keep screen on and Lock rotation.
  Settings › Reader shares the list.
- Search (owner, 6 Dec 2026), reader and PDF Page view: the header is the field alone, full width, neutral outline,
  no count, one x at the right (clears, then closes). Previous and next are two round buttons floating under the
  header on the right while there are hits. The summary ("1 of 500+ results", "No results") sits just above the
  keyboard; with the keyboard closed the hit list opens under it, scrolled to the hit nearest the place.

## Reader chrome (owner, 6 Dec 2026)
Viewer bars use the same round icon buttons as Back and overflow elsewhere: `AppIconButton` standard discs (40 dp disc, 48 dp target) on `surface` with the 1px outline, all colours from `context.colors`; a toggled state (bookmark set, crop on) is `active` (tonal). Search left the Reader and PDF top bars: it is the first entry of the overflow ("Search in book" / "Search in PDF"). The search results sheet chevron points up when collapsed and down when open.
- Viewer position (owner, 6 Dec 2026): every viewer's header holds only back, title, mode toggle and actions; where
  you are lives in the footer's shared label row above the scrubber (PDF Page view, comics, docx, slides, a folder of
  images), with the same gap from the labels to the track as from the track to the buttons. Search opens from the
  overflow in every viewer that has it and uses the same header, buttons and results sheet.
- Sliders (owner, 6 Dec 2026): every slider (page scrubber, brightness, text size, auto page turn) is `AppSlider`,
  Material 3 2024 after Kuber: a `primary` track over `primaryContainer` and a bar thumb with a gap each side. The
  track is 6 dp at rest and grows to 14 dp (thumb 28 to 44 dp) while pressed, on a `Motion` spring (`SliderSpec`).
- Footer line (owner, 6 Dec 2026): the page label's tap target is 32 dp tall, not 48: a 48 dp box left a blank band
  over the text. It is as wide as the label, and Go to is also in the overflow.
