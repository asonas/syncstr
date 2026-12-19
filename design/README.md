# Syncstr UI handoff for coding agents

Start with a **platform, board and root layer**, not the entire redesign. For example, `design/screens/ios-listening.elyx` → `player` is the proposed full player; the `mini` on `albums` is its entry point. The `.elyx` files are editable design references, not runtime views, generated source or evidence of device testing.

## Pick a target

| Client | Implementation notes | Design entry point |
|---|---|---|
| macOS | [SwiftUI and AppKit](handoff/macos.md) | [Library](screens/macos-library.elyx) · [Player](screens/macos-now-playing.elyx) |
| Windows | [Rust and GPUI](handoff/windows.md) | [Listening](screens/windows-gpui-listening.elyx) |
| iPhone and iPad | [SwiftUI](handoff/ios.md) | [Listening](screens/ios-listening.elyx) |
| iPhone Duo | [Adaptive iOS layout](screens/ios-duo.md) · [iOS integration](handoff/ios.md#iphone-duo) | [Library](screens/ios-duo-library.elyx) · [Player](screens/ios-duo-player.elyx) |
| Android | [Kotlin views](handoff/android.md) | [Listening](screens/android-listening.elyx) |

The [screen index](screens/README.md) includes onboarding, settings, individual states and alternative designs. New cross-platform design work should cover all four clients and the adaptive iPhone Duo layout. This does **not** expand the requested scope of a native implementation change.

## Before editing

1. Read [AGENTS.md](../AGENTS.md), the [repository map](../README.md#code-and-documentation-map), [DESIGN.md](../DESIGN.md), [review standards](../CODING_STANDARDS.md) and the relevant client guide. The [design status index](../docs/design-status.md) identifies approved references. These Elyx proposals do not by themselves supersede approved behavior or platform rules. If a visible conflict matters, state it and confirm the intended change before replacing an approved interaction.
2. Check that **the same revision** contains [elyx.json](../elyx.json), this entire directory, and the referenced app assets and code. A separate checkout cannot see uncommitted work. Do not copy only a single screen or publish changes without permission.
3. Identify the board and root layer. Follow imports into [blocks](blocks/README.md), [components](components/README.md), [tokens](tokens/README.md) and [artwork](assets/README.md). Bare imports start at the directory containing `elyx.json`. Inspect `children`, instance overrides, hidden layers and `connections`. Board coordinates arrange examples; they are not app layout constraints.
4. If Elyx tools are available, use `elyx_tree` and `elyx_render` on the requested root and inspect the active states. Otherwise read the source and request a rendered reference if visual details are ambiguous. Do not claim a pixel comparison from source alone. Verify `meta.code` against the **target** client: a shared design component may inherit a different platform's source path.
5. Trace the current action from the UI to its state owner and back. Record what must survive navigation, refresh, resize and interruption. Prefer the smallest change to the existing view. Do not replace the player, network or persistence layer just to match a screenshot.

## Shared acceptance checks

| Interaction | Expected result |
|---|---|
| Browse → detail → Back | Preserve origin, selection and scroll anchor. Sorting and search do not mutate the queue. Keep hidden albums out of normal results. |
| Mini-player → full player → Back | Opening details does not toggle playback. Preserve queue occurrence, position, repeat and shuffle. Test pause, resume, seek, previous and next, including disabled boundaries. |
| Connect → inspect → confirm or cancel | Check the returned identity before changing libraries. Cancellation and failed inspection must not silently replace the active library. Test first launch separately from changing a host. |
| Save, retry, cancel or remove | Distinguish explicit saves from playback cache. Preserve completed saves and the scope of destructive actions. Check unavailable, waiting and failed states even when not drawn. |
| Layout and access | Check narrow and wide layouts, long Japanese and Latin titles, missing artwork, empty and loading states, supported appearances, text scaling, focus, accessibility labels and the last row behind the player. |

Use [player interactions](../docs/player-interaction-spec.md), [Apple offline saves](../apps/macos/OfflineSaves.swift) and [connection states](../docs/onboarding-and-connection-states.md) with the current source. Separate design targets from shipped capabilities. Fixture titles, covers, counts, dates, addresses and versions are illustrative. Bind real model values and native controls; never ship the mock status bars, camera shapes, window buttons or sample values as UI.

## Copy into a coding session

```text
Read design/README.md and the linked client notes. Implement only:
Client: iPhone, including adaptive iPhone Duo layout
Board and root: design/screens/ios-listening.elyx → player
Related states: design/screens/ios-duo-player.elyx → closed, opened, queue, tabletop
Entry and return: albums.mini.now → full player → same album list

Before edits, map the existing view and state owner, list differences from the
proposal and flag conflicts with approved behavior. Reuse native controls and
existing data. Keep the other clients unchanged unless shared code is affected.
After edits, compare the affected states with the render and report the checks
below. Do not commit, push, distribute or change signing configuration.
```

## Completion report

- **Scope:** board, root, native files changed and any intentional visual differences.
- **Behavior:** before → action → after → return; note each affected platform, including unchanged clients and why.
- **Evidence:** build, automated tests, visual comparison, interaction checks and physical-device checks separately. Name the tested configuration without personal paths, hostnames, identifiers or logs. State what was not run and why.
- **Follow-up:** unresolved design decisions, unsupported states or regressions. A successful build is not visual verification. If design sources changed, validate affected `.elyx` files and importers and review the rendered boards.
