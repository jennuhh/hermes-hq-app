# Menu & Settings Row Uniformity

Hermes HQ uses native Apple `UIMenu` / `UIAction` menus and grouped SwiftUI Settings cards. Because UIKit draws any `UIAction.subtitle` or `UIMenu.subtitle` on a second line (growing a row from ~24 pt to ~36 pt on Mac and ~44 pt to ~60 pt on iPhone), selective subtitles create uneven, ragged menus and push actions off-screen.

## Standing Rules

1. **One uniform height per menu.** Action, filter, switcher, and context menus are strictly **1-line** (`subtitle == nil`). Never mix 1-line and 2-line rows inside the same menu or section.
2. **Use native state, not subtitles.**
   - Active selection: use `.state = .on` (checkmark) inside pickers/submenus, never `"In Use"` or repeating current values under every submenu row.
   - Unavailable actions: use `.attributes = .disabled` (system dimming), never per-row `"Offline"`, `"Still Replying"`, `"Unavailable"`, or `"Speech to Text is off"` subtitles. The screen banner or control state already tells the user why.
   - VoiceOver keeps full context via `accessibilityValue` / `accessibilityHint`.
3. **No live telemetry in menu rows.** Menus are navigation and action triggers—not dashboards. Don't put counts, prices, usage percentages, model summaries, or version numbers as second lines under menu actions (`Model`, `Prompts`, `Usage & Limits`, `Model Prices`, `Versions`, provider model counts).
4. **Keep choices distinguishable.** Preserve the meaningful part of a long name and its gateway, provider or version. Keep the full spoken label. If the menu cannot show enough context, use a searchable picker. Give the results page a removable summary of active restrictions that remains visible through search and no matches.
5. **Dedicated mode pickers.** When every option requires an explanation, show the same second-line treatment for every choice. Keep ordinary menus single-line.
6. **Grouped Settings, More and Info.** Choose one layout for comparable controls in the available text column. [HQFormRow](../../App/Kit/HQFormRow.swift) and `hqFormGroup` measure peers using the active font. Reserve the icon and disclosure columns independently.
   - When the group fits, place values at the trailing edge. Otherwise place them under their own titles and allow wrapping. Omit an empty value without reserving a blank line. Keep each disclosure at its usual trailing edge. Mac source lists retain their own idiom.
   - At large text sizes let essential words wrap. Release space used by decorative icons where necessary. Avoid shrinking the distinguishing part of a name.
   - Keep a consequence required for a safe decision beside its control. Shared guidance belongs in a section footer. Make optional help reachable separately from the action.
   - Use a separate full-width row for segmented choices or a multiline editor. Keep creation actions distinct from a list of two-line objects.

See also the [current interface guide](design.md).
