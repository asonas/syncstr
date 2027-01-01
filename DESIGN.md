# Syncstr — Design

## How to Use This Document

Use the [design-status index](docs/design-status.md) to find the current library
review. Prototype motion, earlier layout references, and archived alternatives
have separate roles; their presence does not supersede the current review.

For layout, wording, dimensions, and state presentation, prioritize the platform guidance below. Brand and icon decisions and the later Splice web reference have different scopes. Do not directly map web pixel values or page structures onto macOS point values or window layouts.

## Apple Platforms: Liquid Glass

macOS and iOS follow the native Liquid Glass design system. The Apple platform guidance in this section takes precedence over the later Splice web rules for navigation, floating controls, materials, shadows, and foreground colors. Preserve the Syncstr palette in the content layer and its blue action accents.

Official sources:

- [Adopting Liquid Glass](https://developer.apple.com/documentation/TechnologyOverviews/adopting-liquid-glass): use standard framework components, remove interfering custom backgrounds, avoid excessive glass, and verify accessibility settings.
- [HIG: Materials](https://developer.apple.com/design/human-interface-guidelines/materials): distinguish the floating control layer from content and use semantic foreground colors that remain legible on the material.
- [HIG: Layout](https://developer.apple.com/design/human-interface-guidelines/layout): communicate hierarchy through placement, grouping, and alignment; distinguish controls from content.
- [Applying Liquid Glass to custom views](https://developer.apple.com/documentation/SwiftUI/Applying-Liquid-Glass-to-custom-views): apply `glassEffect` after layout modifiers; use `GlassEffectContainer` when coordinating multiple glass surfaces.

Implementation rules:

- Prefer native navigation, toolbars, sheets, search fields, sliders, and button styles. Use native `glassEffect(.regular, in:)` for a custom floating control surface such as the macOS player. Do not simulate glass with a translucent fill, hand-drawn border, blur, or shadow.
- Keep glass in the navigation and control layer. Keep album artwork, track rows, and other content on the existing content surfaces. Do not stack glass backgrounds on individual controls inside a glass bar. A bar containing separate controls is not one large interactive button.
- Use semantic primary and secondary foreground styles on glass. Do not force Fog or white onto the material solely to match a static screenshot. Let the system adapt material contrast, tint preferences, reduced transparency, and reduced motion; verify those states before claiming support has been visually checked.
- Figma defines information hierarchy, alignment, and optical size; its flat material previews do not define glass rendering. For the macOS mini-player, preserve the preferred Figma order: artwork and track information, transport, then time labels above seeking. Music.app informs grouping and optical spacing, not additional unsupported controls.
- Keep the 704-by-72-point macOS player envelope, 40-point artwork, 32-point transport targets, and 20/24-point transport icons. Give the artwork and text group 232 points including its 8-point internal gap; use 16-point horizontal outer padding and gaps between groups. Keep title and artist 4 points apart. Distinguish these control dimensions from spacing tokens.
- Inspect the actual app with content behind the glass, both empty and playing states, long track names, narrow windows, focus and pointer states. A successful build or the presence of `glassEffect` does not establish visual correctness.

## Appearance

macOS, iPhone, and iPad offer System, Light, and Dark in Settings. Default to
System and persist the choice on the device. Apply it to library windows,
Settings, and presented playback screens, including native controls and materials.

The [mobile appearance comparison](https://www.figma.com/design/KtfBubkg9KiK5LuLHIm8Qt?node-id=135-325)
and [macOS light reference](https://www.figma.com/design/KtfBubkg9KiK5LuLHIm8Qt?node-id=139-1754)
define the light palette. The shared `Appearance.xcassets` supplies adaptive
content, sidebar, control, primary/secondary text, separator, and accent roles.
Light uses white content, `#F5F6F8` sidebar surfaces, `#EDEFF3` control surfaces,
`#202126` text, `#5C6069` secondary text, and `#2A65D1` action text/icons. Dark
retains the existing palette. Keep `#1253FF` for filled Play and current-track
backgrounds, with white text and icons in both appearances. Native glass uses
semantic foreground styles and system materials.

These appearance rules override the dark-only surface examples in the later web
reference. Album artwork is library content and does not change with appearance.
Outline artwork inside its rounded bounds with a single physical pixel of the
adaptive separator color so white artwork remains distinct from light content.

Artwork corner radii follow the [Elyx screens](design/screens/README.md) and
scale with the cover: 4 points in iPhone and iPad album details, 6 in queue
rows, 7 in list rows and the iPhone mini-player, 10 in album grids and the Mac
artist browser, album details and playlist details,
12 in the Recently Added shelf, and 14 in the full players. Artist rows use a
circular cover. `ArtworkRadius` in the shared appearance file holds these
values. They replace the 4-pixel image radius of the later web reference.

## iPhone UI Guidance

In the playlist browser on iPhone and iPad, list folders first at each level. Sort folder names and the combined list of smart playlist snapshots and regular playlists in the same UTF-8 byte order as the Mac sidebar.

The [iOS Music-inspired exploration](https://www.figma.com/design/KtfBubkg9KiK5LuLHIm8Qt?node-id=18-3) defines information hierarchy and alignment. Preserve the existing UI colors and use the spacing scale below, without adding a separate iOS spacing scale.

- Use native navigation, tabs, the tab bottom accessory, sheets, and sliders. Let the system provide Liquid Glass for navigation and controls; keep content on the adaptive content surface. Do not cover the mini-player accessory with an opaque background.
- Use system typography with Dynamic Type. Inter and Noto Sans JP in Figma are preview substitutes. Allow long titles to wrap and use one album column at accessibility text sizes.
- In the full player, inset artwork 20 points from each edge. Inset metadata and seeking 32 points from the leading edge and 20 from the trailing edge. Align the visible trailing edge of the original Regen dots SVG with artwork and seeking, accounting for its 3-point transparent inset separately from its 44-point hit target.
- Group title and artist with 4-point spacing and equal text size, emphasizing the title with weight. Use 20 points between artwork, metadata, and seeking; use 32 points before and between transport controls. Transport targets are 64 points with 36-point skip icons and a 48-point play/pause icon.
- Center album artwork and metadata above Play and the track list. Keep mini-player artwork small and its playback action separate from opening the player.
- The full player places Shuffle, Previous, Play/Pause, Next, and Repeat in one row. Play/Pause is a 64-point Button Blue circle with a white icon; Shuffle and Repeat are 44-point circles on the sidebar surface and use the accent color when active. Repeat still cycles off, all, and one, and marks one with a small “1”. Seeking uses the accent color. Volume is an icon and slider below the transport. Queue rows show the position, cover, title, artist, and duration; the current row uses Button Blue with white text.
- In compact width, Recently Added shows the newest month as a horizontally scrolling shelf of large covers and earlier months as rows. Wider layouts and accessibility text sizes keep the month grid. The library landing page keeps its category links above this content. Artist rows show a circular cover and the album count.
- A first launch with no library shows a welcome page with Connect to Host and the sample library. Both enter the existing inspect-then-confirm connection flow. On iPhone and iPad the address and confirmation steps follow `ios-onboarding.elyx`: a back button instead of Cancel, the host-to-device diagram, QR scanning, the address field, and full-width capsule actions at the bottom. The address step keeps a small sample-library link, because a host changed later from Settings has no other way to it.
- Choose layouts from the available space. A window at least 700 points wide keeps the library list beside the album opened from it, and a wide player shows the queue beside the controls. Narrowing the window returns to one pane with the same album, queue, and position. iPad keeps its category sidebar. Phone landscape also drops the decoration from the host address and confirmation steps and puts the confirmation actions side by side, so the address, its error, and the library name stay on screen. Phone landscape has no player design: there the title and artist stay on one line each and the vertical spacing tightens so the transport stays on screen. The iOS player puts the queue beside the controls when its sheet is at least 700 points wide and the window, not the sheet, is wider than tall: the iPad page sheet stays taller than wide in a landscape window. Known limitation: rotating while dragging the seek slider ends the drag, because the player rebuilds the slider for the other layout. Playback stays at the last position reached.
- Use original SVGs from `kazdenc/regen-icons` for app-owned icons. Native system chrome remains system-managed. Artwork comes from the library, not the fictional Figma fixture.
- Treat safe areas, native control metrics, icon optical offsets, and touch-target sizes as constraints rather than spacing tokens. Verify normal text, long text, accessibility text sizes, and narrow screens on iOS 27. Physical-device playback remains a separate check.

### iPhone and iPad Library Operations

The [library experience review](https://www.figma.com/design/KtfBubkg9KiK5LuLHIm8Qt?node-id=147-471)
defines the current album actions and player states. Center Play on iPhone,
with equal 44-point targets for Shuffle on the left and Save on the right.
Shuffle uses the native SF Symbol as a narrow exception to the Regen-only rule.
On wide iPad and macOS details, align this action group's bottom with the artwork
bottom and its leading edge with the title. Preserve the action width across
save states. Track save state is an icon with actions and reasons in its menu;
album-wide cancellation is named explicitly.

The library landing content and Recently Added destination use shared addition
order. Native tab minimization moves the iPhone player accessory into the bottom
row on downward scrolling. Artist links open album-based artist details centered
once on the origin album, with normal back navigation.

- Use native navigation and search controls. On iPad, keep library categories in a `NavigationSplitView` sidebar and allow the system to collapse it for narrow windows. Keep navigation identity stable while resizing. iPhone keeps its library, search, and settings tabs.
- Adapt album grid columns to the available width, using one column at accessibility text sizes. Album details use side-by-side artwork and metadata only when the content is wide enough; otherwise center them vertically.
- Place the title/artist sort action at the trailing edge of the album navigation bar. A tap opens details. Sorting and search do not change the playback queue. Album visibility comes from the host; the apps list hidden albums but do not hide or restore them.
- Place an icon-only save action with a minimum 44-point target beside Play in details, retaining progress, cancellation, retry, and removal states. Returning from details centers the opened album.
- Album track rows show a play icon for the current or hovered track, with blue/white current-track styling and a preparation spinner while loading. Touch operation does not depend on hover.
- Search does not request focus automatically. End editing when acting on content or scrolling, and preserve the query when leaving the field. Text editing retains normal space entry; playback shortcuts apply outside editing.
- Show playback diagnostic copying next to a failure and in the Settings diagnostics list. Preserve the shared attempt IDs, retry chain, redaction, retention limits, and JSONL export format.

The [iPhone and iPad layout reference](https://www.figma.com/design/KtfBubkg9KiK5LuLHIm8Qt?node-id=123-196) uses existing Syncstr components and fictional artwork. Its flat navigation preview does not override native Liquid Glass rendering.

## macOS UI Guidance

The [macOS Music-inspired exploration](https://www.figma.com/design/KtfBubkg9KiK5LuLHIm8Qt?node-id=47-2) defines the library layout and reusable controls. Keep the Syncstr palette and native system typography; Inter and Noto Sans JP in Figma are preview substitutes.

- Keep the sidebar 208 points wide. Use a 300-point artist browser on wide windows, reducing it to 180 points when the content area is below 800 points. Keep artist selection visible while browsing grouped albums. When the artist's albums have less than 420 points, use 16-point margins and compact track rows: 8-point gaps and a save-state icon instead of the save column. Below 300 points these rows also drop the duration, so the title stays readable.
- Use 32-point content margins, 20-point grid column gaps, 32-point grid row gaps, and 4-point title/artist gaps. The album grid adapts from a minimum card width of 196 points, so the Elyx `albums` board width (859 points for the grid after the sidebar, its divider and the margins) shows four covers of about 200 points. Cards match that board: 10-point cover radius, a 15-point bold title and a 13-point artist. The Recently Added month grid uses the same cards.
- On wide album details, use 272-point artwork, a 32-point artwork/metadata gap, and 48 points above the title group. Stack artwork and metadata when the content area is below 640 points. Set the title in 28-point bold.
- Draw the Play action in album, playlist and artist details as a 112-by-36-point capsule with an 18-point glyph and a 14-point label, following the artist detail in the Elyx library design. Place Shuffle before it and Save after it as 36-point icon buttons on a circular control background, with 8-point gaps.
- Use 48-point album track rows and 32-point song table rows. Round the current row's background by 10 points in album, artist, playlist and queue rows, and by 4 in the song table. Draw separators inside row bounds. Preserve full titles in accessibility labels and help text when visible text truncates.
- Use original Regen Icons SVGs, pinned to `64c0e165c3ce6d5c9d7329acf5762306f86d6b1d`, for app-owned library and playback controls. Keep native window chrome and search icons system-managed. In macOS track rows, center the original 20-point dots SVG in a 32-point target inside the row's 8-point horizontal padding. Its visible edge is 16.5 points from the selected background edge (8 padding + 6 target inset + 2.5 SVG inset). Do not offset the target outside the row. This differs from the iPhone full-player artwork/seek alignment rule.
- Center the native Liquid Glass player in the content area excluding the sidebar. Limit it to 704 by 72 points, with a 20-point bottom inset. In compact windows keep track information and transport visible; seeking remains available in the full playback view. Reserve scrollable space below content so the player does not prevent access to the final row.
- These dimensions describe controls and responsive constraints, not an additional spacing scale. Use only the shared spacing tokens for gaps and padding.

### Information and Actions

- The [album selection and sorting design](https://www.figma.com/design/KtfBubkg9KiK5LuLHIm8Qt?node-id=83-3) adds a circular, icon-only sort menu beside search. Its custom three-line icon follows the Lucide specification (24-point canvas, centered 2-point strokes, round caps and joins). This approved icon is an exception to the Regen-only rule above.
- In the macOS album grid, click opens the album immediately. The context menu offers “Open Album,” then “Change Artwork…” and, for an album whose cover the listener chose, “Return to Automatic Artwork.” The cover in the album detail offers the same two artwork items. Changing artwork opens a native sheet: a search field prefilled with the album title, the release list with thumbnails and the details that tell releases apart, and the actions at the bottom. Nothing is applied until the listener confirms a release or a file.
- Sort by title or artist, with the other field as the secondary key, in ascending or descending natural order. Sorting applies to the visible album list, including hidden albums and search results, without changing the playback queue.
- Do not repeat the sidebar selection as a content heading such as “Albums.” Omit headings such as “Library,” “Now Playing,” or “Playback Queue” when they do not help explain an action or information. Remove spacing reserved for any removed heading.
- Communicate selection and playback through backgrounds, colors, and icons. Do not repeat visually apparent state with “Selected” or “Playing” text. Supply VoiceOver labels and accessibility attributes such as selection state.
- Show waiting, sending, failure, and other states needed to choose the next action. This is not a blanket rule to remove status text.
- Keep Recently Added, albums, artists, tracks, hidden albums, and the host's playlists in the persistent sidebar, each destination with its own icon. List playlists as a folder tree under a “Playlists” caption, with folders first at each level. Sort folders by name and sort smart playlist snapshots together with regular playlists by name. Compare UTF-8 bytes so ASCII names use case-sensitive ASCII order. A folder row expands in place, a playlist row opens the playlist detail, which reuses the album detail layout and track rows. Pin “Refresh Library” below the scrolling list. Do not add a heading that repeats the brand or a button to close the sidebar.
- The macOS Now Playing view places a 400-point cover, title, artist and album, seeking, transport, and volume in a 400-point column beside the queue when the content is at least 800 points wide, and stacks them otherwise. Below 900 points the queue beside it uses compact rows and a 32-point column gap. The cover shrinks, down to 160 points, when a long title or a playback failure needs the height. It carries its own transport, so the floating player is hidden while it is open. Queue rows show the cover with the title above the artist; the heading shows only the track count. Queue rows have no save column: a saved track shows a small check beside the duration, and a pending save shows its state there.
- In the macOS Now Playing queue, the arrow keys and Control-N/P move a keyboard selection, and Return plays it. Moving does not change playback. Draw the selection as a 2-point outline: accent on a control background, or white inside the current row's accent background. Announce the row it reaches to VoiceOver.
- Opening the macOS Now Playing view slides it up from the bottom over the library, and closing reverses this. With Reduce Motion it fades instead.
- In the macOS Now Playing view, Shuffle and Repeat are circular, icon-only buttons like Back. An active mode uses the accent color. Repeat cycles through off, all, and one, and marks one with a small “1”. Shuffle keeps the SF Symbol exception; Repeat and the volume icon beside the trailing volume slider are Regen icons. Search there filters the queue by title and artist without changing the library search, and clears when the view closes.
- Put host connection controls in Settings on both platforms. Keep save progress and cancellation visible.

### Album Details

Follow Music.app's information placement: group the album title, artist, and track count beside the artwork, with Play below them. The button starts with the first track in disc and track-number order. Place the track list directly below.

- Place the icon-only Back action and search in a shared header inside the content column, to the right of the sidebar divider. Use 8-point horizontal header insets and 32-point content insets to distinguish navigation controls from album content. Extend this header into the hidden titlebar area so controls occupy the top row rather than leaving an empty titlebar above them. Keep sidebar content clear of the window controls. Returning to the album grid centers the album that was open.
- Place an icon-only download action beside Play. Preserve save progress, cancellation, retry, and local-copy removal states.
- Abbreviate an aggregate of multiple track artists to `V.A.` in the detail header. Preserve a consistent, explicit album artist, full credits in browsing, and individual track artists.
- In album track rows, show Play in place of the track number when hovered or when the track is current. Preserve the existing playback action. Follow the [approved track selection design](https://www.figma.com/design/KtfBubkg9KiK5LuLHIm8Qt?node-id=103-1142): Iron background on hover, Button Blue background with white text and icons for the current row. Keep song-table row styling separate.

### Onboarding

- Follow `macos-onboarding.elyx`. Windows at least 800 points wide show a 372-point column with the logo and covers beside a 372-point step column, 48 points from it. Narrower windows stack the logo above the step.
- Welcome, folder scanning, the host address, confirmation and help are steps in this column, not sheets. Connecting to a host from Settings keeps the same steps in a sheet.
- The confirmation step draws no Cancel button; Edit Address returns to the address step and Escape cancels.

### Settings

The [approved settings proposal](https://www.figma.com/design/KtfBubkg9KiK5LuLHIm8Qt?node-id=200-3) groups the settings by what a host reader manages.

- iPhone and iPad use one native `Form`: Library, Saved Music, Playback Cache, Appearance, then Playback Diagnostics and the version. Appearance and diagnostics open their own screens.
- The Mac Settings window uses tabs: General (appearance, version), Library, Storage (saved music, playback cache), and Advanced (playback diagnostics). Tab icons follow the Elyx settings design: the Regen settings, layers and activity glyphs, and the design's disk glyph for Storage. The Library tab puts Choose Folder and Done below its panel; the host actions are blue and red text.
- Library shows the library name and host address, track count, last refresh time, Refresh Library, Change Host, and Disconnect. Without a host it shows only Connect to Host. Checking a changed host library appears only after a refresh finds one.
- Saved music and the playback cache are separate sections. The separation tells that saved music does not count toward the cache limit; do not add a caption for it. The automatic cellular transfer toggle sits in Saved Music on iPhone and iPad.
- Let grouping and placement explain. Add a caption only where an action's result could be misread: the diagnostics footer says copied records include track titles and device identifiers, and deleting all saved music or disconnecting asks for confirmation. Clearing the cache keeps the playing file and needs no confirmation.
- Do not show a success message for actions whose result is already visible, such as the last refresh time after Refresh Library.

### Search and Windows

- Place search in the upper-right corner. Use “Search Albums,” “Search Artists,” or “Search Tracks” according to the visible section.
- Indicate focus within the input field. Check the actual screen for an unwanted bright band around it or extra space above it when focused.
- Continue the sidebar/content divider to the top of the window. Make sidebar rows clickable across their background padding.
- Obtain the search height from NSSearchField's standard size rather than stretching only its outer frame. Use extraLarge on macOS 26 or later and large on earlier versions. Verify that text, icons, and the focus ring align within the same height in normal and focused states. The Splice Input Field reference informs typography and spacing; it does not specify a fixed macOS search height.

See [CODING_STANDARDS.md](CODING_STANDARDS.md) for verification after changes.

## Selected brand and icon colors

The selected icon combines shape **A2.3**, palette **C2**, and the subtle **F2** trail blur. See the [selected Figma design](https://www.figma.com/design/KtfBubkg9KiK5LuLHIm8Qt?node-id=12-2).

| Role | Color | Use |
|---|---|---|
| Brand indigo | `#4338ca` | Icon background |
| Brand pale white | `#eef2ff` | Foreground S and trailing layers |

These colors apply to the icon. They do not replace the UI's Signal Blue `#528fff`, Button Blue `#1253ff`, or Carbon/Graphite backgrounds. The Splice reference below restricts new accent colors in the UI; the selected icon uses the palette above.

### Trailing layers

On a 256 × 256 canvas, keep the foreground S fully opaque and sharp. Place two copies behind it using the same shape and color:

| Layer | Offset from foreground | Opacity | Blur radius |
|---|---|---|---|
| Near trail | Right 6, down 6 | 42% | 2 |
| Far trail | Right 12, down 12 | 20% | 4 |

Shift the foreground S left 6 and up 6 from its single-layer position to center the combined mark. Scale offsets and blur with the canvas size.

### Rationale and implementation

- Opaque `#eef2ff` on `#4338ca` has approximately 7.07:1 luminance contrast, calculated using [WCAG's relative luminance and contrast definitions](https://www.w3.org/TR/WCAG22/#dfn-relative-luminance). This measures contrast, not brand quality; it does not describe the translucent trails.
- Indigo `#4338ca` on Graphite `#232426` has approximately 1.97:1 contrast. The icon therefore pairs indigo with pale white.
- The selected icon is included in the [iOS assets](apps/ios/Sources/Assets.xcassets/AppIcon.appiconset/) and [macOS assets](apps/macos/Assets.xcassets/MacAppIcon.appiconset/). [build.sh](apps/macos/build.sh) defines the manual build; [project.yml](apps/ios/project.yml) defines distribution targets.

## Splice — Style Reference
> midnight recording studio — a dark, weightless space where the only thing that ever gets loud is the music.

**Theme:** dark

Source measurements are normalized; roles and recommendations are interpreted. Font summary lists are independent, not paired by position. HTML examples are reconstructions, not source components.

Splice operates as a midnight recording studio: deep charcoal canvases, near-borderless surfaces, and a single electric blue accent that cuts through the darkness like a signal light. Typography splits between SoehneBreit at whisper-weight for editorial headlines and Inter Variable as the dense workhorse, creating a deliberate contrast between performance and utility. Components stay flat and weightless — cards sit on near-identical surface tones, shadows are replaced by hairline inset strokes, and elevation comes from the photography itself. Color is rationed: one blue carries links and interactive elements, a saturated yellow-green appears as rare text punctuation, and everything else recedes into grayscale. The product — sound — is the only thing that ever gets loud.

## Tokens — Colors

| Name | Value | Token | Role |
|------|-------|-------|------|
| Signal Blue | `#528fff` | `--color-signal-blue` | Violet supporting accent for decorative details and low-frequency emphasis. Do not promote it to the primary CTA color |
| Button Blue | `#1253ff` | `--color-button-blue` | Violet supporting accent for decorative details and low-frequency emphasis. Do not promote it to the primary CTA color |
| Voltage Yellow | `#f1f607` | `--color-voltage-yellow` | Rare text accent — highlight punctuation, featured labels, emphasis. Used sparingly, only when a word needs to flash against the dark canvas. Never on backgrounds |
| Carbon | `#121214` | `--color-carbon` | Primary page canvas, card surfaces, input fields, footer. The dominant working surface at 425 occurrences across every context |
| Obsidian | `#000000` | `--color-obsidian` | Deepest dark — image containers, nav surface, full-bleed backgrounds. Creates the bottom of the surface stack |
| Platinum | `#ffffff` | `--color-platinum` | Primary text, inverted button text, icon fills. The only true white in the system; appears 1506 times across every text context |
| Graphite | `#232426` | `--color-graphite` | Dominant canvas background, secondary button surface. Sits one step lighter than Carbon, used when a surface needs to feel like a different plane without using shadow |
| Fog | `#a6a8ad` | `--color-fog` | Muted text, nav items, secondary labels, inactive links. The first step down from white in the type hierarchy |
| Ash | `#c8c9cc` | `--color-ash` | Button borders, icon strokes, hairline dividers, ghost control outlines. The border that doesn't feel like a border |
| Slate | `#63656d` | `--color-slate` | Borders, dividers, inactive controls. Darker than Ash for when a divider needs to recede further |
| Iron | `#45464d` | `--color-iron` | Elevated surfaces, button borders, nav separators. The highest dark in the stack — used for the 1px inset stroke that replaces shadows |

## Tokens — Typography

### InterVariable (custom) — Workhorse for all UI text — body, nav, buttons, inputs, cards, footer. The variable axis allows weight shifts (400→500→600→700) within a single family. Universal -0.015em tracking creates a compact, efficient reading rhythm across every size. · `--font-intervariable-custom`
- **Substitute:** Inter
- **Weights:** 400, 500, 600, 700
- **Sizes:** 12, 13, 14, 16, 18, 20, 26
- **Line height:** 1.20, 1.25, 1.43, 1.50
- **Letter spacing:** -0.0150em
- **Role:** Workhorse for all UI text — body, nav, buttons, inputs, cards, footer. The variable axis allows weight shifts (400→500→600→700) within a single family. Universal -0.015em tracking creates a compact, efficient reading rhythm across every size.

### SoehneBreit (custom) — Editorial display headlines. The wider, geometric cut of SoehneBreit at weight 400 creates a distinctive voice — headlines don't shout, they announce with quiet authority. The 0.071em tracking (applied at 14px) appears on uppercase eyebrow labels, creating the system's only wide-tracked text. Weight 400 only — bold is never used. · `--font-soehnebreit-custom`
- **Substitute:** Inter (with +2% horizontal scaling and 0.071em tracking on uppercase)
- **Weights:** 400
- **Sizes:** 14, 28, 36, 48, 54
- **Line height:** 1.25, 1.43
- **Letter spacing:** -0.0150em, 0.0710em
- **Role:** Editorial display headlines. The wider, geometric cut of SoehneBreit at weight 400 creates a distinctive voice — headlines don't shout, they announce with quiet authority. The 0.071em tracking (applied at 14px) appears on uppercase eyebrow labels, creating the system's only wide-tracked text. Weight 400 only — bold is never used.

### Soehne (custom) — Subheadings — bridges the gap between SoehneBreit display and Inter body. Used at 20px for secondary headings that need editorial weight without display scale. · `--font-soehne-custom`
- **Substitute:** Inter
- **Weights:** 400
- **Sizes:** 20
- **Line height:** 1.25
- **Letter spacing:** -0.0150em
- **Role:** Subheadings — bridges the gap between SoehneBreit display and Inter body. Used at 20px for secondary headings that need editorial weight without display scale.

### Type Scale

| Role | Family | Weight | Size | Line Height | Letter Spacing | Token |
|------|--------|--------|------|-------------|----------------|-------|
| caption | — | — | 12px | 1.2 | -0.18px | `--text-caption` |
| body-sm | — | — | 14px | 1.43 | -0.21px | `--text-body-sm` |
| body | — | — | 16px | 1.5 | -0.24px | `--text-body` |
| subheading | — | — | 20px | 1.25 | -0.3px | `--text-subheading` |
| heading-sm | — | — | 28px | 1.25 | -0.42px | `--text-heading-sm` |
| heading | — | — | 36px | 1.25 | -0.54px | `--text-heading` |
| heading-lg | — | — | 48px | 1.25 | -0.72px | `--text-heading-lg` |
| display | — | — | 54px | 1.25 | -0.81px | `--text-display` |

## Tokens — Spacing & Shapes

**Base unit:** 4px

**Density:** comfortable

### Spacing Scale

| Name | Value | Token |
|------|-------|-------|
| 4 | 4px | `--spacing-4` |
| 8 | 8px | `--spacing-8` |
| 16 | 16px | `--spacing-16` |
| 20 | 20px | `--spacing-20` |
| 32 | 32px | `--spacing-32` |
| 48 | 48px | `--spacing-48` |
| 64 | 64px | `--spacing-64` |
| 80 | 80px | `--spacing-80` |
| 120 | 120px | `--spacing-120` |

### Border Radius

| Element | Value |
|---------|-------|
| nav | 1440px |
| cards | 4px |
| images | 4px |
| inputs | 4px |
| buttons | 8px |
| pill-buttons | 60px |

### Shadows

| Name | Value | Token |
|------|-------|-------|
| subtle | `rgba(0, 0, 0, 0.07) 0px 0px 0px 1px inset` | `--shadow-subtle` |

### Layout

- **Section gap:** 80px
- **Card padding:** 20-32px
- **Element gap:** 8-16px

## Components

### Promotional Banner
**Role:** Top-of-page announcement strip

Full-width #528fff background, centered white text at 14px Inter weight 400, with an inline link. Padding 8-14px vertical. Sits above the navigation as a separate band.

### Navigation Bar
**Role:** Primary site navigation

Black (#000000) background, sticky to top. Logo left, link group center (Fog #a6a8ad, 14px Inter, 16-20px horizontal spacing), utility actions right. Inner pill elements use 1440px radius (fully rounded). Height approximately 60px.

### Filled Button (Primary)
**Role:** Interactive action trigger

#1253ff background, #ffffff text, 8px border-radius, 16px vertical / 20px horizontal padding. Inter weight 500-600 at 14px. The system's solid interactive element — deeper and more grounded than the Signal Blue links.

### Ghost Button
**Role:** Secondary interactive trigger

Transparent background, #c8c9cc or #ffffff border (1px), #ffffff text, 8px border-radius, 8px vertical / 20px horizontal padding. Inter weight 400-500 at 14px. Used for actions that should not compete with the filled button.

### Pill Button
**Role:** Rounded utility button

60px border-radius, compact padding (8-10px vertical, 16-20px horizontal). Used for tag-like actions, filter pills, and small interactive chips. Typically #ffffff fill with #000000 text when inverted, or transparent with #ffffff text on dark.

### Hero Section
**Role:** Full-bleed landing visual

Full-viewport-width photograph (no radius, edge-to-edge). Overlaid text sits left-aligned, 48-54px SoehneBreit weight 400 in #ffffff with -0.72 to -0.81px letter-spacing. Body text at 16-18px Inter in #ffffff or rgba white. A filled blue button sits below the headline at 20px from the last line.

### Content Card
**Role:** Grouped content surface

#121214 background, 4px border-radius, 20-32px padding, optional 1px #232426 or #45464d hairline border. No drop shadow. Content sits flat on the canvas, separated only by the surface tone shift and border line.

### Input Field
**Role:** Text input control

#121214 background, 1px #45464d border, 4px border-radius, 12-14px vertical / 16px horizontal padding. Inter weight 400 at 14px. Placeholder text in Fog #a6a8ad. No focus glow — the border simply shifts to Signal Blue #528fff on focus.

### Inline Link
**Role:** Text-level navigation

#528fff color, Inter weight 400-500 at 14-16px, no underline by default. Underline appears on hover at 1px offset. The system's most-used color — 351 occurrences.

### Footer
**Role:** Site-bottom content

#000000 background, 48px+ vertical padding, Inter 12-14px in Fog #a6a8ad for body text. Links in #ffffff. Minimal visual weight — the footer recedes.

## Do's and Don'ts

### Do
- Use #528fff Signal Blue for all links and interactive text — it is the system's only persistent color voice
- Apply -0.015em letter-spacing to all text at all sizes for the compact reading rhythm
- Use SoehneBreit weight 400 for headlines — never bold, the whisper-weight is the voice
- Separate surfaces with 1px borders in #45464d or #232426, never with drop shadows
- Use 8px radius for standard buttons and 60px for pill-shaped interactive elements
- Apply 0.071em tracking to uppercase SoehneBreit labels at 14px for the editorial eyebrow pattern
- Let photography provide all visual elevation — full-bleed images carry the weight that shadows would

### Don't
- Never use #f1f607 Voltage Yellow on backgrounds — it is text-only punctuation
- Don't add drop shadows to cards or panels — the system is intentionally flat
- Never set SoehneBreit to bold weight — it only exists at 400 in this system
- Don't introduce new accent colors — the palette is grayscale plus two signals (blue, yellow-green)
- Avoid pure white backgrounds — the canvas is always Carbon #121214 or Graphite #232426
- Don't center-align body text — left-align for editorial reading rhythm
- Never use more than one chromatic color per component — the system rations color

## Surfaces

| Level | Name | Value | Purpose |
|-------|------|-------|---------|
| 0 | Graphite Canvas | `#232426` | Page background — the dominant working surface |
| 1 | Carbon | `#121214` | Card surfaces, sections, input fields |
| 2 | Obsidian | `#000000` | Deepest dark — full-bleed images, nav surface |
| 3 | Iron | `#45464d` | Elevated borders, inset strokes, the system's only 'raised' element |

## Elevation

Elevation is intentionally absent. The only shadow in the system is a 1px inset stroke (rgba(0,0,0,0.07) 0px 0px 0px 1px inset) used to create hairline separation on dark surfaces. Cards don't float — they sit on near-identical tones, differentiated only by the 1px border between Carbon and the slightly lighter Iron. This creates a flat, weightless feel appropriate for a creative tool that needs to stay out of the way of the work. If something needs to feel important, it gets a photograph, not a shadow.

## Imagery

Photography is the hero: full-bleed, atmospheric, and moody. The signature treatment is interior spaces — rooms, studios, domestic environments — captured in dramatic colored light (the green-tinted room in the hero is characteristic). Photography is high-key in color but low-key in contrast, creating a cinematic, almost editorial feel. Images are edge-to-edge with 4px radius or no radius at all, never contained in rounded cards. Product screenshots and illustrations are absent — the photography IS the product communication. The visual density is image-heavy at the hero level, transitioning to text-dominant in body sections.

## Layout

Full-bleed layout with no content max-width constraint — the nav, hero, and footer all span the full viewport. The hero is a single full-bleed photograph with left-aligned text overlaid in the lower-left quadrant, following a classic editorial pattern. Body content sits centered or left-aligned within the full-width canvas. The promotional banner at the very top is a separate full-width band. Section rhythm is spacious — 80px between major sections, with breathing room around photography. Navigation is a dark sticky top bar with a separated promotional strip above it. The grid is not rigidly columnar at the page level; content blocks are positioned with generous margins, and the only grid structure appears in card clusters and feature lists.

## Agent Prompt Guide

primary action: no distinct CTA color
**Quick Color Reference**
- text: #ffffff
- background: #121214
- border: #45464d
- accent: #528fff
- button fill: #1253ff
- highlight: #f1f607

**Example Component Prompts**

1. Create a full-bleed hero section: a large dark-toned photograph filling the entire viewport with no border-radius. Overlaid in the lower-left, a headline at 54px SoehneBreit weight 400, #ffffff, letter-spacing -0.81px. Below it, a filled blue button (#1253ff background, #ffffff text, 8px radius, 16px 20px padding, Inter weight 500 at 14px).

2. Create a content card: #121214 background, 4px border-radius, 1px #45464d border, 24px padding. Headline at 28px SoehneBreit weight 400 in #ffffff, body text at 16px Inter weight 400 in Fog #a6a8ad. No drop shadow.

3. Create a ghost button: transparent background, 1px #c8c9cc border, #ffffff text, 8px radius, 8px 20px padding, Inter weight 400 at 14px. Include a small play icon (▷) in white to the left of the text.

4. Create a navigation bar: #000000 background, 60px height, sticky to top. Logo (wordmark in #ffffff, Inter weight 700 at 16px) on the left, nav links (#a6a8ad, Inter weight 400 at 14px, 20px horizontal gap) in the center, and a filled blue button (#1253ff, 8px radius, Inter 14px weight 500) on the right.

5. Create an input field: #121214 background, 1px #45464d border, 4px border-radius, 12px 16px padding. Placeholder text 'Search samples...' in #a6a8ad, Inter weight 400 at 14px. On focus, border shifts to #528fff.

## Similar Brands

- **Spotify** — Dark-mode media platform with a near-monochrome palette and a single green accent — the same rationed-color approach where the product (audio) is the only loud element
- **Bandcamp** — Dark music marketplace with editorial typography and full-bleed album photography — similar weightless surface treatment with hairline separation instead of shadows
- **Native Instruments** — Music production tools with dark UI, condensed type, and minimal chrome — the same professional-tools-meets-creative-tool balance
- **Ableton** — Dark-mode creative software with weightless surfaces and photography-led marketing — the same philosophy of letting the medium (sound/light) do the visual heavy lifting

## Quick Start

### CSS Custom Properties

```css
:root {
  /* Colors */
  --color-signal-blue: #528fff;
  --color-button-blue: #1253ff;
  --color-voltage-yellow: #f1f607;
  --color-carbon: #121214;
  --color-obsidian: #000000;
  --color-platinum: #ffffff;
  --color-graphite: #232426;
  --color-fog: #a6a8ad;
  --color-ash: #c8c9cc;
  --color-slate: #63656d;
  --color-iron: #45464d;

  /* Typography — Font Families */
  --font-intervariable-custom: 'InterVariable (custom)', ui-sans-serif, system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
  --font-soehnebreit-custom: 'SoehneBreit (custom)', ui-sans-serif, system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
  --font-soehne-custom: 'Soehne (custom)', ui-sans-serif, system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;

  /* Typography — Scale */
  --text-caption: 12px;
  --leading-caption: 1.2;
  --tracking-caption: -0.18px;
  --text-body-sm: 14px;
  --leading-body-sm: 1.43;
  --tracking-body-sm: -0.21px;
  --text-body: 16px;
  --leading-body: 1.5;
  --tracking-body: -0.24px;
  --text-subheading: 20px;
  --leading-subheading: 1.25;
  --tracking-subheading: -0.3px;
  --text-heading-sm: 28px;
  --leading-heading-sm: 1.25;
  --tracking-heading-sm: -0.42px;
  --text-heading: 36px;
  --leading-heading: 1.25;
  --tracking-heading: -0.54px;
  --text-heading-lg: 48px;
  --leading-heading-lg: 1.25;
  --tracking-heading-lg: -0.72px;
  --text-display: 54px;
  --leading-display: 1.25;
  --tracking-display: -0.81px;

  /* Typography — Weights */
  --font-weight-regular: 400;
  --font-weight-medium: 500;
  --font-weight-semibold: 600;
  --font-weight-bold: 700;

  /* Spacing */
  --spacing-unit: 4px;
  --spacing-4: 4px;
  --spacing-8: 8px;
  --spacing-16: 16px;
  --spacing-20: 20px;
  --spacing-32: 32px;
  --spacing-48: 48px;
  --spacing-64: 64px;
  --spacing-80: 80px;
  --spacing-120: 120px;

  /* Layout */
  --section-gap: 80px;
  --card-padding: 20-32px;
  --element-gap: 8-16px;

  /* Border Radius */
  --radius-md: 4px;
  --radius-lg: 8px;
  --radius-2xl: 16px;
  --radius-full: 60px;
  --radius-full-2: 100px;
  --radius-full-3: 128px;
  --radius-full-4: 180px;
  --radius-full-5: 1440px;

  /* Named Radii */
  --radius-nav: 1440px;
  --radius-cards: 4px;
  --radius-images: 4px;
  --radius-inputs: 4px;
  --radius-buttons: 8px;
  --radius-pill-buttons: 60px;

  /* Shadows */
  --shadow-subtle: rgba(0, 0, 0, 0.07) 0px 0px 0px 1px inset;

  /* Surfaces */
  --surface-graphite-canvas: #232426;
  --surface-carbon: #121214;
  --surface-obsidian: #000000;
  --surface-iron: #45464d;
}
```

### Tailwind v4

```css
@theme {
  /* Colors */
  --color-signal-blue: #528fff;
  --color-button-blue: #1253ff;
  --color-voltage-yellow: #f1f607;
  --color-carbon: #121214;
  --color-obsidian: #000000;
  --color-platinum: #ffffff;
  --color-graphite: #232426;
  --color-fog: #a6a8ad;
  --color-ash: #c8c9cc;
  --color-slate: #63656d;
  --color-iron: #45464d;

  /* Typography */
  --font-intervariable-custom: 'InterVariable (custom)', ui-sans-serif, system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
  --font-soehnebreit-custom: 'SoehneBreit (custom)', ui-sans-serif, system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
  --font-soehne-custom: 'Soehne (custom)', ui-sans-serif, system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;

  /* Typography — Scale */
  --text-caption: 12px;
  --leading-caption: 1.2;
  --tracking-caption: -0.18px;
  --text-body-sm: 14px;
  --leading-body-sm: 1.43;
  --tracking-body-sm: -0.21px;
  --text-body: 16px;
  --leading-body: 1.5;
  --tracking-body: -0.24px;
  --text-subheading: 20px;
  --leading-subheading: 1.25;
  --tracking-subheading: -0.3px;
  --text-heading-sm: 28px;
  --leading-heading-sm: 1.25;
  --tracking-heading-sm: -0.42px;
  --text-heading: 36px;
  --leading-heading: 1.25;
  --tracking-heading: -0.54px;
  --text-heading-lg: 48px;
  --leading-heading-lg: 1.25;
  --tracking-heading-lg: -0.72px;
  --text-display: 54px;
  --leading-display: 1.25;
  --tracking-display: -0.81px;

  /* Spacing */
  --spacing-4: 4px;
  --spacing-8: 8px;
  --spacing-16: 16px;
  --spacing-20: 20px;
  --spacing-32: 32px;
  --spacing-48: 48px;
  --spacing-64: 64px;
  --spacing-80: 80px;
  --spacing-120: 120px;

  /* Border Radius */
  --radius-md: 4px;
  --radius-lg: 8px;
  --radius-2xl: 16px;
  --radius-full: 60px;
  --radius-full-2: 100px;
  --radius-full-3: 128px;
  --radius-full-4: 180px;
  --radius-full-5: 1440px;

  /* Shadows */
  --shadow-subtle: rgba(0, 0, 0, 0.07) 0px 0px 0px 1px inset;
}
```
