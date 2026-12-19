# Syncstr on iPhone Duo — design proposal

These boards show snapshots of one resizable iPhone experience, not separate device routes. They reuse the iPhone screens and content. The review canvases use one third of the [screenshot pixel dimensions](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications); do not use these dimensions as runtime breakpoints.

## Layout and continuity

- [Player](ios-duo-player.elyx): keep the playback session, elapsed position, queue occurrence, shuffle and repeat state. Expanding from either the player or its queue shows both. On collapse keep the last focused pane. In a tall, partially folded layout keep the cover above the fold and the metadata, scrubber, transport, volume and scrollable queue below it. Do not interrupt an in-progress seek on resize.
- [Library](ios-duo-library.elyx): preserve the selected item and scroll anchor when expanding an album or artist into a list/detail view. Without a selection, expand the two-column album grid to four when there is room. Avoid the fold between columns; never split a cover. Keep sorting local to the collection. Selecting an album does not replace the playback queue.
- [Settings](ios-duo-settings.elyx): the two narrow frames are positions in a single form. Keep the current section, pending changes and any presented confirmation when the form reflows. Show library and saved music together, separate from the playback cache.
- [Connection](ios-duo-onboarding.elyx): keep the same draft address, validation and confirmation state. Retain the QR action and sample option. A camera session may introduce a reserved region not shown in the inactive-camera examples.

## Implementation reference

Use available space and size classes, not a model check or hinge-angle threshold. Keep navigation above content arrangements. A navigation split view suits the library. A split arrangement suits the player: distribute its content horizontally or vertically and adapt the margins to any reserved region. The blank space at the fold is flexible, not a permanent hardware divider. Preserve system bar placement, including outer-edge controls in multitasking and horizontal bars in inner portrait. The static chrome is a placement reference only.

Before shipping, check live resizing, left and right Split View, both camera states, Dynamic Type and VoiceOver focus in the iPhone Duo simulator. These boards do not test runtime behavior.

Apple references: [Designing for iPhone Duo](https://developer.apple.com/design/human-interface-guidelines/designing-for-iphone-duo) · [Prepare your app](https://developer.apple.com/iphone-duo/prepare/).
