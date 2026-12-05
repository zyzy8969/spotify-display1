# Shared brief for redesign helper agents (2026-12-05)

Repo: C:\Users\Zyan\Desktop\spotify-display1, branch feat/redesign. Read CLAUDE.md first (hard rules).
iOS app: SpotifyDisplay.swiftpm/Sources/SpotifyDisplay/ (SwiftUI, iOS 16 minimum). It CANNOT be compiled on this
Windows machine: write code that compiles first time (check every API exists on iOS 16, every symbol you use
exists — grep for it — and types match). The cloud CI build is the check; the lead runs it.

Brand "the box" (Figma file M8eYwdD1G5j8ZTuXVkwyKW; renders in docs/design-review/24-27*.png — look at them):
- Black and white only; colour means status only: blue = Bluetooth / the box (theme.display), green = on /
  connected / done (theme.spotify), red = error / destructive (theme.destructive). No orange.
- Hard square corners: 2-4 px (theme.buttonCornerRadius = 3, theme.artCornerRadius = 2). Never rounded pills.
- Night #0E0E0C / day white. Use ONLY theme tokens from `@Environment(\.theme)` (Theme.swift): background,
  artSurface (flat panel fill), ink, inkSoft, inkFaint, rule, primaryFill/onPrimary, display, spotify, destructive.
- Text via `.themeText(role)` (ThemeTypography.swift): .heading (big page title), .sheetTitle, .row, .rowValue,
  .eyebrow (small mono caps labels like "STYLE", "ALL TIME"), .statNumber/.statCaption, .footnote, .button, .mono.
- Reusable pieces in ThemeComponents.swift: SheetHeader (shows a big title when the page is a tab), BoxSegmented
  (square segmented control), AppTabBar, KeychainHousing (mini box). Panels = rows on one flat artSurface
  RoundedRectangle(cornerRadius: 3); section labels = .eyebrow in inkFaint above the panel.
- Sub-pages of the Box tab use a "< Box" back link and a big .heading title (see Status light / Stats / Saved on
  your box / Advanced renders).
- Good motion: short easeOut 0.2-0.3 s or springs; respect accessibilityReduceMotion. Keep VoiceOver labels.
- Never show the LED's hex code. The board has no front light.

Rules for helpers:
- Edit ONLY the files your task names (you may create new .swift files; list them in your report so the lead
  re-runs ios/gen_xcodeproj.py). NEVER edit: BLEManager.swift, GifLibrary.swift, GifSearch.swift (the owner has
  uncommitted edits there), platformio.ini, src/, docs/DEV_HANDOFF.md, or any file another helper owns.
- Do not change behaviour/BLE protocol; this is UI. Do not commit or push. Do not run gen_xcodeproj.py.
- If a Figma element needs data the app doesn't have, show what exists and say so in the report; don't invent.
- Final report under 250 words: files changed/created, what each page now looks like, anything not built and why,
  and what the owner should check on the phone.
