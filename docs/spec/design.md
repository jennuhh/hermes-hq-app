# HQ interface rules

Use this page for current cross-feature decisions. [Menus and grouped rows](menu-uniformity.md) are part of the same guide. The [milestone 1 study](06-native-feel-and-design.md) preserves earlier rationale. Later product decisions apply to the surfaces they name. Record intentional exceptions with their scope and a regression example. Protocol specifications keep their existing precedence.

## Meaning and layout

1. Show the page title once. A list identifies the object, what needs attention, its scope and time. A form aligns labels, values and controls. A reader preserves its scroll position. A decision names the action, effect and path back.
2. Use the same identity in visible and spoken labels. Preserve the distinguishing end of a long name. In combined results reserve room for the gateway. Keep saved photos and heads, with Shapes as the default.
3. Show one unread mark per object. Reserve a face overlay for current activity when the row already has an unread indicator. Routine work uses secondary text. An answer needed from the person gets a distinct symbol or words and an attention color. Keep failure, overdue work and destructive verbs distinct from ordinary choices. An added plan step and a completed step have different marks.
4. A request for input takes precedence in the standard Sessions filters. Working includes running conversations. New includes unread or temporarily retained conversations. Both exclude requests for input and archived chats. A running unread chat may appear in both. Preserve separate project completion semantics and aggregate unread totals. Make Chats and Projects independently selectable.
5. Name effective filters beside results during search and on a miss. Clearing a restriction should preserve the query and remaining filters. Show a first-load error and Try Again before considering an empty result. Keep cached content during refresh failures. Use the shared delayed progress and slow-read states.

## Appearance

- Use the look’s title, body, secondary and footnote roles. Keep monospace for code and technical values. Use aligned digits for changing times. Use the same icon column for peers. On Mac, clamp essential style sizes after snapping and UI Scale.
- Choose spacing by relationship from [HQScale](../../App/Theme/HQScale.swift). Start with 2–4 design points for a title and detail, 8 between close controls, 12 between icon and text, 16 for a Native phone page margin and 24 between sections. Honor look-specific gutters and the Mac idiom’s [layout tokens](../../App/Theme/MacTokens.swift). Convert design points once.
- Give each group one backing. Use the More and Settings card fill for Tasks, Tiles, Favorites, Goals and project headers. Use the grouped page behind collections of cards so white cards stay visible in light mode. Keep open lists plain, media tiles full bleed, paused and completed goals muted, and the selected Soft Cards and sheet treatments intact.
- Use native glass only. Follow the selected density, skin, body font, saved bubble style and corner settings. A nested block’s curve must fit inside its parent. Keep the selected composer and the user’s outgoing message color.
- Use [HQBadge](../../App/Kit/UI/HQBadge.swift) for compact status. Resolve the label against the actual fill. Aim for 4.5∶1 on small text. Preserve legibility over pictures and glass. Supply text or a symbol when color conveys state. Avoid extra outlines around controls inside already framed groups.

## Interaction

- Keep app-owned touch targets at least 44 × 44 pt, with unique non-overlapping hit areas. Draw compact controls within those targets. Retain native pointer dimensions, keyboard equivalents, visible focus, and a way to use each gesture through accessible actions.
- Keep the invoking control and draft stable across sheets, keyboard transitions and window resizing. Preserve platform Back, Close, Cancel and Save conventions. Use the shared phone sheet close button. A pending question may minimize while still awaiting an answer. No credential content belongs on a lock screen.
- A write locks at activation. Keep its label width steady, announce progress once and allow correction without losing focus. An error explains the next action. A safe retry keeps a neutral role. Copy only what its label promises.
- Keep Undo local to the window. Passive feedback cannot commit a pending delete. Group consecutive chat deletions in the same recovery batch and restart the clock. Restore only failed writes. Keep unrelated actions independent.
- Follow the shared motion and haptic settings. Preserve a cached first frame, the reader’s anchor and the beginning of a streaming reply. Reduce Motion preserves the state change. Respect keyboard focus, speech, Bold Text, high contrast and reduced transparency.

## Check a change

Exercise the affected flow in Native and the applicable Hermes or OpenClaw look. Compare a narrow phone, an iPad pane and a Mac window. Check selected and unselected states, errors and empty results, default and accessibility text, long labels, right-to-left, light and dark, keyboard and spoken output. For shared filters, check IDs and counts on Windows. Use fixture data for captures and keep private content out of saved examples.
