# Menu & Settings Row Uniformity

Hermes HQ uses native Apple `UIMenu` / `UIAction` menus and grouped SwiftUI Settings cards. Because UIKit draws any `UIAction.subtitle` or `UIMenu.subtitle` on a second line (growing a row from ~24 pt to ~36 pt on Mac and ~44 pt to ~60 pt on iPhone), selective subtitles create uneven, ragged menus and push actions off-screen.

## Standing Rules

1. **One uniform height per menu.** Action, filter, switcher, and context menus are strictly **1-line** (`subtitle == nil`). Never mix 1-line and 2-line rows inside the same menu or section.
2. **Use native state, not subtitles.**
   - Active selection: use `.state = .on` (checkmark) inside pickers/submenus, never `"In Use"` or repeating current values under every submenu row.
   - Unavailable actions: use `.attributes = .disabled` (system dimming), never per-row `"Offline"`, `"Still Replying"`, `"Unavailable"`, or `"Speech to Text is off"` subtitles. The screen banner or control state already tells the user why.
   - VoiceOver keeps full context via `accessibilityValue` / `accessibilityHint`.
3. **No live telemetry in menu rows.** Menus are navigation and action triggers—not dashboards. Don't put counts, prices, usage percentages, model summaries, or version numbers as second lines under menu actions (`Model`, `Prompts`, `Usage & Limits`, `Model Prices`, `Versions`, provider model counts).
4. **Keep dynamic titles concise.** Use `ModelNames.shortProviderName(_:)` for provider rows, `"Add to Favorites"` / `"Remove from Favorites"` for bookmark toggles, and pre-truncate dynamic strings (e.g., browser tab titles) to ~34 characters so no single row wraps onto 2 lines. When disambiguating identical names or surfacing urgent status in a switcher (e.g., twin gateways or unread count on another gateway), format it inline on one line (`Name · 1 New`).
5. **Small dedicated mode pickers: all-2 or all-1.** Only a dedicated, self-contained mode picker where *every* option requires a 1-line explanation may use `subtitle` (e.g., `Steer` / `Queue`, `Approval Mode`). Never mix 1-line actions into that menu.
6. **Grouped Settings, More & Info cards: all-1 or all-2.** Every row inside a single `Section` must share the same line count and avatar/icon size at standard text sizes.
   - **Title wins over value (`NavRow`, `ValueRow`, key/choice rows).** Keep titles at `.lineLimit(1)` with `.layoutPriority(1)` and trailing values at `.lineLimit(1)` with tail/middle truncation so a long value (e.g., `"Two-Note Comfort"`) never wraps one sibling row's title onto 2 lines.
   - **Trailing values over second lines.** Render status, key previews, provider names, context window sizes, and search contexts trailing on 1 line (`valueCell` / trailing `HStack`), stacking vertically only at `typeSize.isAccessibilitySize`.
   - **Descriptions belong in section footers, tooltips, and accessibility hints.** Never put multi-line explanatory prose inside individual `SwitchRow`, key, or maintenance rows mixed beside 1-line siblings (Settings › About, Voice › Live Words / Speech to Text, Keys, Status & Maintenance, Bot Info › Conversations). Use `HQSectionFooter`, `.accessibilityHint(...)`, and Mac `.help(...)`.
   - **Never mix row heights per-row with `ViewThatFits`.** Lists like More › Bot Profiles must use one layout for all rows at standard text sizes and switch all rows together at `typeSize.isAccessibilitySize`.
   - **Clamp dedicated 2-line lists.** When every row in a section intentionally has 2 lines (e.g., Providers, Live Voices), clamp both title and subtitle to 1 line at standard sizes so a long email/host never inflates a single row to 3 lines, and put 1-line action buttons (`Add Provider…`) in their own section.
