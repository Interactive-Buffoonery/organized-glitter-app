# iOS design and implementation notes

Start with the [design rules for iPhone and iPad](../../../DESIGN.md).
This file covers the SwiftUI layouts, colors and type in the app. The
[planned palette update](#planned-palette-update) describes what will change.
[ADR 0001](adr/0001-retain-native-backgrounds.md) records the earlier choice
of backgrounds.

The Shelf layout follows Option B in the [layout previews](mockups/redesign-options.html)
and the [design audit](mockups/redesign-audit.md).

## Shelf

- **Shell.** Home, Library, Notes, and an ordinary labeled Search tab in the native
  tab bar. Search uses `.searchable`.
  Open Account from the Home toolbar avatar or directly from the iPad sidebar.
  Create is the toolbar `+` `CreateMenu` on Home and Library.
  Randomizer opens from the Library toolbar on iPhone and beside the craft
  heading on iPad. Library’s More menu still opens Stats, Randomizer, and the
  separate section-number tool. None of these has a tab. Completed library picks save to
  shared online spin history; section numbers are unsaved. Offline picks remain
  usable without queuing history writes. Stats opens on the current year.
  Choose All time or a year, filter by craft and browse the finishes behind
  each month’s count. Tap a finish in the downloaded library to see its
  details. Back returns to the same month.
- **iPad.** The `.sidebarAdaptable` `TabView` gives each craft a `TabSection`:
  Diamond art and Coloring, each with an All row, then one row per non-empty
  shelf with its on-device count, plus a `+` section action to create that craft.
  Pages live inside their
  coloring book; Coloring search finds both books and pages. The toolbar `+`
  can choose a book and open its page-count editor to generate pages. The
  collapsed tab bar shows the
  crafts as peers of Home and Search. The single Library tab shows only on
  iPhone, so there is no nested `NavigationSplitView`.
- **Library.** The iPhone craft picker shows Diamond art and Coloring;
  Coloring lists books. Home’s page-status shortcuts open page results in Search
  with a visible status summary and a Clear filter action.
  The filter row shows the selected status and count, the sort direction,
  filters and a view picker. Each craft remembers its view on this device.
  Covers pairs artwork with credits, specifications and a date. Compact fits
  more art across each shelf. List puts the same details beside a thumbnail.
  Table has sortable columns and stacks each row’s fields in narrow windows.
  All four open the same details and expose the item’s status to VoiceOver.
  In regular width, columns adapt inside a 1,060-point content width. Two
  short shelves can sit side by side when every shelf fits in half the width.
  At accessibility sizes, compact width uses one column. Regular width keeps
  multiple columns when space permits: Covers and Compact start at 300 points,
  List starts at 360, and minimum widths increase by 60 points per accessibility
  size. Narrow windows fall back to one flexible column when that minimum
  cannot fit. The largest accessibility size uses one full-width column in every mode.
  Artwork stays at most 420 points wide so wider text does not create oversized
  covers. Text wraps, cards grow vertically, and list rows stack. The
  filter controls stack when their full labels cannot fit. With All selected,
  every mode retains status shelves, active work first, with a Home-style
  header that opens the shelf. Sort orders items within each shelf.
  Kit dates follow the sort field and shelf. A finished kit shows its
  finish date and active kits can show their last update. Books show their
  publisher and the number of pages colored.
  A craft with nothing in it hides
  the filter row and shows one "Add your first kit" (or book) prompt that
  opens the editor. In regular width a Caveat heading repeats the
  navigation title (the craft or shelf), since iPadOS 26 hides a tab root's navigation title when the
  tab bar is at the top.
- **Home.** New users choose crafts in a welcome sheet. Account keeps the
  same controls. Returning users can open or dismiss What’s new. The default
  order puts the latest activity first and groups the rest by craft. The
  craft filter and sort menu let people focus on one craft, older work or a
  title. The featured project has a prominent Log progress button. Other
  projects have a pencil action. A summary shows in-progress counts and this
  month’s finishes. With no work in progress, Home offers the stash and
  shortcuts for creating a kit or book.
- **Notes.** Search captions and project or book titles. Filter by craft,
  year, project or book. The feed groups notes by month, newest first. Photos
  only hides entries without images. The continuous photo grid opens the
  whole entry before zooming, and Back returns to the grid. The month picker
  jumps through long journals. Home, Create and Notes share a target picker
  that puts active work first and keeps a selected project or book in scope.
- **Kit and page details.** Fit the entire photo above the title on a phone
  and beside it when there is room on iPad. Recheck the available width
  when an editor opens. Keep the title, credits and status together.
  The toolbar and Progress section open the same log editor. Browse
  progress opens a searchable journal for this kit or page with a month
  picker and a photo grid. Keep unrevealed mystery photos out of previews.
  Group progress entries by month. Put the day and weekday above each note
  on compact screens and beside it on wide screens. Put captions directly
  under their photos and text-only notes on the page, separated by thin rules.
  Offer Show more after six lines for text-only entries over 280 characters.
  Keep photo captions visible in full. Use a single background behind the
  caption and its photo, including any gaps beside a tall image. Show a
  photo without a caption on its own. Use Undated for unreadable dates.
  Show a known width or height even if the other measurement is missing.
  Keep the color count visible when the diamond count is unknown.
  Kit and book details separate the source link from the company or
  publisher website. Keep the credit visible offline. Show Mystery book
  near the title when enabled.
- **About sections.** Separate sections with a thin rule. Keep facts compact.
  Edit opens the same form as the toolbar. Keep status, progress dates and
  colors in reach. On a wide iPad, put kit specs or page tools beside the art.
  Show the year on dates outside the current year. Preview four colors.
  View all opens the full key. Copy always includes every color.
- **Kit albums.** Show the count and a Manage action. At capacity, show
  Album full and explain how to free a spot. Keep a selected replacement
  available while the user manages space. Keep both date shortcuts near
  status for kits in progress, on hold or completed. Always show saved dates.
- **Colors.** A page previews its printed color strip and personal swatches
  separately. Open either preview to see that set of photos and notes above
  the symbol key. At large accessibility sizes the switch becomes a menu.
  Finish a draft or cancel it before switching sets.
- **Progress photos.** Choose From progress notes in the kit album or page
  photos to browse by date and caption. Preview the full photo before
  setting it as the cover or main photo. The note menu offers the same
  action with a confirmation. When editing a note, show the saved photo
  alongside the caption and date. Keep saved photo discards a proposed
  replacement. Confirm before replacing the attachment.
- **Saved notes.** Put notes about a kit above its journal and notes about a
  book above its pages. Show more expands a long note. Edit notes opens
  the regular editor with the notes field first.
- **Books.** Keep the cover compact so the grid starts near the top. Use
  the main page photo or, if it is missing, the latest progress photo.
  Show the completion percentage beside the progress bar. The In progress
  filter includes paused pages and pages with a palette chosen. Completed
  and Not started each have their own filter. Go to page reaches
  pages beyond the first batch. Clear a filter if it hides the requested
  page or a page just edited. Give each page and its status separate
  controls. Offer Undo beside the grid or page where the status changed.
  Keep the lazy grid out of a lazy vertical stack to avoid layout loops at
  the largest accessibility size. Book details jumps to the publication
  information below the grid. History opens a journal for just that book,
  with links back to each page.
- **Page edits.** Show the whole photo, subject, status and dates in Edit
  Page. A new finish date previews Completed. Clearing a new date restores
  the draft status. Keep the date shortcuts on the page.
- **Page navigation.** Previous and Next move within one book without
  adding to the Back stack. Back from a page opened in the grid returns
  to the page last viewed. From Home or Search the book name opens the
  book. Disable page turns while editing the title, a note or mediums,
  selecting a photo, or resolving an uncertain save.
- **Covers.** `CoverArtwork` fills a 4:5 frame for gallery and book covers.
  `GeneratedCover` gives records without art a Berry Cream gradient seeded
  by record ID, the title in Caveat and a craft glyph.
- **Titles.** Use one visible Caveat large title per screen. Prefer
  `UINavigationBarAppearance`. Use the in-content heading described above
  when iPadOS hides the navigation title.
- **Statuses.** `DiamondStatus`, `BookStatus`, and `PageStatus` carry the label
  and SF Symbol for every select value on the backend.

## Current design reference

Detail and navigation follow the approved artwork-first Option 2 B described
above: soft status chips, compact section actions, and Home, Library, Notes, and Search
in one native tab group. Simulator screenshots in the implementation PRs record
the native result.

The earlier six-screen boards in
[native refinement](design-previews/native-refinement/README.md) remain references
for unaffected screens. Their detail layouts and tab bars are superseded by
Option 2 B. Real record content and native platform behavior take precedence
over illustrative labels and artwork in design mockups.

## Historical D reference

The earlier Overview and Library migration used
`Interactive-Buffoonery/organized-glitter`,
branch `design/ios-mockup-studio`, revision
`0135e6d3caa73ea01224bda27c8e0abbb954fd19`:

- `docs/design-previews/ios-mockup/README.md`
- `docs/design-previews/ios-mockup/client/phone.tsx` and `client/styles.ts`
- `docs/design-previews/organized-glitter-ios.html`, the standalone refinement
  named by the README, including its compact actions and Notes refinements.

Those previews record earlier layout experiments. Use the
[current background rules](../../../DESIGN.md#the-top-of-the-screen) when building
a screen. The prototypes simulated saving, Notes and sharing.

## Historical native refinement

Verification of the earlier Overview and Library layout is recorded in
[Native refinement validation](native-refinement-validation.md).
That Overview used a single system heading, compact craft selection, artwork rows,
See all in progress, Wishlist, and Completed shortcuts, then its count summary.
Library kept peer craft segments on iPhone and the craft sidebar on iPad. Search,
status, and sort operated on the server; the grid showed title and written status,
with page counts for books. Company and artist credits remained available in detail.

Overview and Library share the same interactive detail destination. Diamond
photos are dated progress-note images. Coloring-page photos append to the
existing multi-file field. Book details query their own pages and edit the book's
page count through the existing editor; they do not directly create page records.

## Historical migration evidence

Earlier runtime checks and screenshots are recorded in
[Overview validation](overview-validation.md),
[Library validation](library-validation.md), and
[Account entry validation](account-entry-validation.md).

At that revision, Library used peer craft
segments (Diamond art / Books / Pages), native search, a quiet status menu,
and an artwork-led two-column gallery. Captions then preferred company,
publisher, or parent book title. Create stays in the scroll content, not the
navigation bar.
iPad keeps a craft sidebar and opens item details on the content stack.
Artwork uses `RecordArtwork` and `PocketBaseClient.fileURL`, with a shared
missing/failed fallback. `listingIdentity` includes a handoff epoch so
returning to the same craft's Wishlist clears search and reloads the
unsearched listing without `apply` starting a second competing load.

The earlier Overview reused `PageHeader` and `SectionHeader`, `QuietActionStyle`
and `ActiveProjectRow` with the quiet presentation of `StatusBadge`.
Rows show uncropped project artwork or the first nonempty page photo through
`PocketBaseClient.fileURL`; missing and failed images have a neutral fallback.
Artwork is record-driven and replaceable. `pageSecondaryForeground` uses existing foreground text in dark mode to meet
contrast over the brightest glow; it uses muted text in light mode. No palette
values change. Rows have no sticker outline, hard
shadow, or decorative icon tile. Status retains its written label and icon.
Large accessibility text changes rows to a vertical layout and craft selection
to a native menu. Quiet controls have no custom movement or animation.

The earlier Overview placed craft selection and active work before a compact
count summary.
Its background belongs to the scroll viewport and extends through safe areas,
not the content stack, so content height does not determine the glow geometry.
Content has a readable maximum width on iPad while the background fills the screen.
Loading, retry, empty, refresh, and detail navigation remain available; failed
refreshes also show an error while retaining in-memory rows.

See all in progress, Wishlist and Completed opened Library with the selected
craft's filter and cleared old search text. Overview showed up to five
recently updated active records per craft. Its summary used server totals.
Notes has since gained its own tab.

Account entry was migrated against the same studio revision while keeping
ADR 0001 backgrounds. The system launch screen uses a solid brand
`LaunchBackground` with a `LaunchWordmark` asset drawn where Welcome places its
wordmark. While session restore runs, Welcome's layout stands in as the splash:
its three sparkles twinkle in place of a spinner, the actions stay hidden, and
the themed background fades in over the flat launch color. Nothing moves on the
way to Welcome. `script/render-launch-wordmark.swift` redraws the launch asset
from the shared `BrandWordmarkArt`. `AccountEntryLayout` owns the padding,
button heights, action spacing, and wordmark size used by Welcome and derives
the renderer offset and canvas from them. Sparkle geometry lives only in
`BrandWordmarkArt`; regenerate the PNGs after changing these metrics. The static
launch image targets the default text size; Dynamic Type can resize the live UI.
Signed-out users land on Welcome (wordmark
with still sparkles above Create account and Sign in) with no authenticated
tabs. `WelcomeView` owns the
signed-out `NavigationStack`. Method selection places Apple (when available), Google, and Discord
above a separated Continue with email action. Provider controls use a centered
300-point column, 52-point minimum touch targets, and 12-point corners. Apple
keeps its native control with a Dynamic Type-scaled minimum height. Google
and Discord use original brand marks on neutral light/dark surfaces; these
provider marks are an exception to the general SF Symbols rule below.

Email sign-in, registration, reset, and verification forms use a 360-point
maximum reading width. Primary actions use the raspberry primary fill and a
280-point maximum width; accessibility text sizes can use the available form
width. Loading preserves the action label and footprint. Secondary actions are
quiet text links; account-switch prompts stack above their action to support
larger text. Welcome retains the shared launch geometry and wordmark.
See [account-entry validation](account-entry-validation.md) for earlier captures
and [auth presentation](auth-presentation.md) for this refinement.

The sticker system (`StickerCard`, `IconBadge`, `PillButtonStyle`, and their
tokens) was removed with the Create tab.

## Variants

Account groups Theme and Background under Appearance. Today `ThemePalette`
offers Lilac Dusk and Raspberry Sunrise. Both use raspberry actions in light
mode and a deep navy background in dark mode. Keep the account's saved
`theme_palette`. The app falls back to Lilac Dusk for missing or unknown
values in the current build. The launch default below replaces that fallback
for new installations and accounts without a saved choice.

`ThemeFlavor` is `system` / `light` / `dark`. Retired Catppuccin raw values
(from older builds or the account's `theme_preference`) fail to parse and fall
back to the device preference. See `AppModel.applyThemePreference`.

### Planned palette update

The approved set includes Berry Cream, Lilac Dusk, Raspberry Sunrise, Sorbet
and Pool Party. The last four use three overlapping glows that fade into the
page color within the top 43% of the screen. Berry Cream keeps its light wash
and dark glow. The [reviewed color values](https://github.com/Interactive-Buffoonery/organized-glitter-web/blob/d32a80bd680648fae08b9f21f71092e4a18d3e2a/src/styles/palettes.css)
differ from the current iOS values even where a name matches.

Keep the iOS choice in `theme_palette`. The [web design guide](https://github.com/Interactive-Buffoonery/organized-glitter-web/blob/d32a80bd680648fae08b9f21f71092e4a18d3e2a/DESIGN.md)
uses `web_theme_palette` for the browser. Leave that field to the web
client. Keep saved choices intact when a palette is unavailable here.

Show each preview with the same background as the full page and a sample
of its selected color. Let the name wrap and expose the selected state
to VoiceOver.

The launch default is Raspberry Sunrise (`raspberry-sunrise`) in both Light
and Dark. Use it when the native preference is missing or empty. The tables
below describe the colors in the current app.

## Semantic tokens

| Token | Light | Dark |
| --- | --- | --- |
| `background` | `#F8E9F6` | `#151533` |
| `foreground` | `#46323E` | `#F7F2F7` |
| `card` | `#FDF5F8` | `#231E3E` |
| `cardForeground` | `#46323E` | `#F7F2F7` |
| `popover` | `#FDF5F8` | `#1D1938` |
| `popoverForeground` | `#46323E` | `#F7F2F7` |
| `primary` | `#D23C77` | `#F58AB5` |
| `primaryForeground` | `#FFFFFF` | `#381423` |
| `secondary` | `#F6DCE6` | `#1D1938` |
| `secondaryForeground` | `#46323E` | `#F7F2F7` |
| `muted` | `#F3E4EC` | `#2D2749` |
| `mutedForeground` | `#765669` | `#BEB1C3` |
| `accent` | `#8535D4` | `#CAA4F9` |
| `accentForeground` | `#FFFFFF` | `#151533` |
| `destructive` | `#C93A4C` | `#F57E7E` |
| `destructiveForeground` | `#FFFFFF` | `#F7F2F7` |
| `border` | `#E5CDD9` | `#474059` |
| `ring` | `#D23C77` | `#F58AB5` |

`accent` stays the brand purple (`#8535D4`) from the original Organized
Glitter identity and the app icon.

## Page background

Attach `Theme.themedBackground` to the scroll view. Apply
`.ignoresSafeArea()` to the background so the color reaches the edges while
controls keep their safe insets. List screens use `.themedScrollBackground()`.
Size the background to the visible window. A longer list should leave the
gradient in the same place.

In `LibraryView`, keep the title and filters clear at the top. In
`DiamondProjectDetailView` and `ColoringPageDetailView`, continue that
background behind the toolbar. Let pinned rows use translucent material
when content scrolls behind them and return to clear at the top. Check
both directions at compact and regular widths, including with an editor
open. See the [screen examples](../../../DESIGN.md#the-top-of-the-screen).

Light backgrounds run from top to bottom.

| Palette | Stops |
| --- | --- |
| Lilac Dusk | `#B59BF0` → `#D3B5F2` → `#F1CBE9` → `#FCE9F0` |
| Raspberry Sunrise | `#F58FB6` → `#F9B7C4` → `#FCD9DA` → `#F6E6F4` → `#E9DEFA` |

Dark backgrounds paint a translucent ellipse over navy (`#151533`).
Raspberry Sunrise uses `#B04A7E` and `#6A2E55` for the first two stops.
The table below gives the Lilac Dusk colors.
The ellipse’s center is `(0.5, 1.18)` and its radii are 120% of the viewport width
and 76% of its height. The glow stays below the viewport and scales
independently on each axis, including on iPad and in landscape.

| Stop | Location | Color | Opacity |
| --- | --- | --- | --- |
| 0 | `0.0` | `#8662A7` | 45% |
| 1 | `0.42` | `#57406D` | 22% |
| 2 | `0.72` | transparent | 0% |

Dark `destructive` uses the web's `--destructive-text` value because native
consumers use it as foreground text. The launch background matches the navy
base. Light appearance retains its existing palette and gradient.

## Typography

- **Caveat** (bundled) is the large-title face, set once per screen through
  `UINavigationBar.applyCaveatLargeTitles()` and scaled with Dynamic Type. It
  is also the generated-cover title. Never use Caveat for body text, labels, or
  buttons. Large-title tracking leaves room for Caveat’s final strokes in
  UIKit’s measured title bounds.
- **Karla** (bundled Google Fonts variable TTF, SIL Open Font License) is the
  interface face. `Font.karla(_:)` maps semantic text styles to their native
  base sizes and uses `relativeTo:` for Dynamic Type. The app root supplies
  Karla body text; explicit headings, captions, and control styles use the same
  helper. Native inline navigation titles and bar controls also use Karla.
  SF Symbols remain platform symbols; the native Sign in with Apple control
  keeps Apple’s typography.
- Text wraps without reserving empty title lines. Accessibility sizes retain
  the existing single-column grids and stacked detail rows. Scroll content
  leaves clearance above the floating tab bar.

## Iconography

SF Symbols only — no emoji, no bundled icon fonts. The web app uses Lucide;
pick the SF Symbol closest to the web app's Lucide choice so the two apps
read as siblings. Established mappings:

| Concept | Web (Lucide) | iOS (SF Symbol) |
| --- | --- | --- |
| Overview / home | `Home` | `house` |
| Library / dashboard | `LayoutDashboard` | `rectangle.grid.2x2` |
| Create | `Plus` | `plus` |
| Randomizer | `Shuffle` | `shuffle` |
| Account | — | `person.crop.circle` |
| Diamond project | `Gem` | `sparkles.rectangle.stack` |
| Coloring book | `Palette` | `books.vertical` |
| Coloring page | — | `pencil.and.scribble` |
| Wishlist | `Heart` | `heart` |
| Purchased | — | `shippingbox` |
| In stash | — | `tray.full` |
| Kitted up | — | `checklist.checked` |
| Completed | `CheckCircle` | `checkmark.circle` |
| Archived | `Archive` | `archivebox` |
| Destashed | — | `shippingbox.and.arrow.backward` |
| In progress | — | `play.circle` |
| On hold | — | `pause.circle` |
| Palette chosen | — | `swatchpalette` |

If a pixel-exact match with web ever becomes a requirement, Lucide ships SVGs
that can be imported into the asset catalog as template symbol images — not
worth the Dynamic Type / weight-matching loss today.

## Accessibility rules (carried over from the original design contract)

- Color is never the only signal: status always pairs an icon with its
  written label (`StatusBadge`).
- Rows and cards combine into single accessibility elements where the parts
  read as one thing.
- General transitions use `Theme.motion` (ease-out-quart, 0.24 s), without
  bounce or elastic motion. A successful detail-menu status save is the exception:
  its status symbol plays one native bounce and a success haptic after the local
  save commits. Reduce Motion removes the bounce; the written status remains
  visible. Failed saves and unchanged selections do not trigger feedback.

## App icon artwork

The app icon uses Sarah's supplied hand-drawn pink and lilac artwork on navy
(`#05051A`), with no added outer border in either appearance. See
[App icon](app-icon.md) for the source and export rules. The Caveat wordmark
remains separate.

### Classic Randomizer page

The library wheel is a navigation destination on both iPhone and iPad, with an
inline result. Status and item controls follow the wheel on compact widths and
occupy the left column on regular widths. Accessibility text sizes stack these
sections. Search only filters visible rows; typed selection IDs remain unchanged.
The Key sheet provides the complete numbered mapping when wedges become dense.

A draw freezes owned candidates and its winner before animating. The top pointer
lands at the winning wedge center, and repeated draws use the complete selected
pool. The wheel uses the web Classic palette and its three-second ease-out spin
through `Theme.randomizerSpin`; this deliberate spin duration is an exception to
the brief general `Theme.motion` transition. Reduce Motion and VoiceOver show
the frozen result without rotation. Tapping the wheel during rotation cuts to the same frozen result. Phone tick
feedback is throttled to one update per 110 milliseconds and stops on cancellation.
Leaving during a spin cancels completion,
and opening a result rechecks the current account and accessible target.

Sarah approved the history/loading/error messages and connection message, the
shared book label “In library”, the completion announcement “Spin complete!
Selected: {item title}”, the separate number-tool title “Pick a section number”,
and the inline result message “This item is no longer available in your library.”
Other authored copy not yet shown to Sarah remains pending explicit review.
