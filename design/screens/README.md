# Screen and state index

Start with the [coding-agent handoff](../README.md). Each row names one board and its **top-level layer symbols**, not routes to implement. Use the exact symbol as `sourceRef` when rendering a frame. Compare states on the same board before editing. See [design status](../../docs/design-status.md) for approval history.

## macOS

| Board | Roots | What to compare |
|---|---|---|
| [Recently Added](macos-recently-added.elyx) | `recentlyAdded` | Month groups, sidebar and floating player |
| [Library](macos-library.elyx) | `albums`, `artists` | Grid vs. persistent artist browser and album tracks |
| [Player](macos-now-playing.elyx) | `nowPlaying` | Artwork, transport and queue side by side |
| [Settings](macos-settings.elyx) | `general`, `library`, `storage`, `advanced` | Four tabs of one window |
| [Onboarding](macos-onboarding.elyx) | `welcome`, `scan`, `address`, `confirm`, `help` | Folder scan **or** remote inspection and confirmation; help returns to input |
| [Headless concepts](macos-headless.elyx) | `firstMac`, `menuBar`, `synchronize`, `requirements`, `migration`, `recovery`, `join` | Separate host-management proposals, not required reader onboarding |

## Windows GPUI

| Board | Roots | What to compare |
|---|---|---|
| [Recently Added](windows-gpui-recently-added.elyx) | `recentlyAdded` | Window shell, navigation and player |
| [Listening](windows-gpui-listening.elyx) | `albums`, `artists`, `player` | Collection, artist browser and full playback |
| [Settings](windows-gpui-settings.elyx) | `host`, `local` | Same modal with different library sources |
| [Onboarding](windows-gpui-onboarding.elyx) | `welcome`, `scan`, `address`, `confirm`, `help` | Local folder vs. remote host paths |

## iPhone and iPad

| Board | Roots | What to compare |
|---|---|---|
| [Listening redesign](ios-listening.elyx) | `recent`, `albums`, `artists`, `player` | Proposed shelf, grid, list and full player |
| [Recently Added reference](ios-recently-added.elyx) | `recentlyAdded` | Alternative monthly grid, **not** another destination. Use `recent` above when asked for the redesign. |
| [Album detail](ios-album-detail.elyx) | `beforeSaving`, `saving`, `saveStates` | Save action, progress and state examples; `saveStates` is a review sheet |
| [Settings](ios-settings.elyx) | `settings`, `scrolled` | Top and lower portions of **one** form |
| [Onboarding](ios-onboarding.elyx) | `welcome`, `address`, `confirm` | Sample entry and host connection flow |

These are phone-sized examples. Preserve existing iPad split navigation; do not treat the Duo boards as iPad specifications.

## iPhone Duo

Read [adaptive layout notes](ios-duo.md). The pairs describe the same task at different available sizes, not a second app.

| Board | Roots | What to compare |
|---|---|---|
| [Library](ios-duo-library.elyx) | `recent`, `recentOpen`, `albums`, `grid`, `album`, `albumsOpen`, `artists`, `artistsOpen` | `grid` is the wide collection; `albumsOpen` includes a selection |
| [Player](ios-duo-player.elyx) | `closed`, `queue`, `opened`, `tabletop` | One playback session across single-pane, two-pane and tall layouts |
| [Settings](ios-duo-settings.elyx) | `settings`, `more`, `wide` | Scroll positions vs. expanded groups |
| [Onboarding](ios-duo-onboarding.elyx) | `welcome`, `welcomeOpen`, `address`, `addressOpen`, `confirm`, `confirmOpen` | Keep the step and draft across resizing |

## Android

| Board | Roots | What to compare |
|---|---|---|
| [Recently Added](android-recently-added.elyx) | `recentlyAdded` | Library shell, grid and bottom navigation |
| [Listening](android-listening.elyx) | `albums`, `artists`, `fullPlayer` | Grid, artist rows and player with queue |
| [Setup](android-setup.elyx) | `welcome`, `address`, `confirm`, `settings` | First connection, confirmation dialog and connected settings |

## Maintaining this index

Keep related states together on a board. Name new boards with the existing `macos-`, `windows-gpui-`, `ios-`, `ios-duo-` or `android-` prefix. Update this index when roots change. Some screens export reusable layers to other boards; inspect importers before moving or renaming them.
