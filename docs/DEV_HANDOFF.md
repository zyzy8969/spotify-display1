# Dev handoff — iOS BLE / background work

Last updated: 2026-12-06

## What was committed

- **2026-12-09, `feat/sync-songtext-gifs`, BLE 1.40 (owner-approved):** faster box update. ffe7 also takes writes
  without response, the board says `CAPS:fwfast`, and `updateFirmware` sends pieces without a reply each (every
  64th and the last with one). The first update onto this firmware still goes at the old speed. Also: the header
  fix (a Color.clear had pushed the page down), Settings' small controls centred, the status bar under the icons.

- **2026-12-09 (owner's list 3), `feat/sync-songtext-gifs`, app + firmware, no BLE wire change:**
  - Settings: the song's title, a thin song bar and small previous / play / next sit in the header between the
    logo and the squares (`HeaderMiniPlayer`); the card is the box only again. Opening / closing, the status bar,
    title and controls fly between the player and the header with the cover (`miniFlyers`, `MiniFrameKey`).
  - Settings is built 1.5 s after launch and kept (hidden), so opening it is a fade plus the flights; it goes back
    to its first page after closing.
  - Words that stay (Aa) on a new cover: no longer drawn with the cover's transition; they fade in once the green
    light is done (board: `st2AfterGreen`, also for a stay message arriving during the green; app:
    `showSongTextMirror` waits `songTextDelayMs` after DRAWN).
  - Aa faster: laid-out words are cached per song / place / align; the fade is ease-out on the box (`st2Morph`,
    1 - u^3) and on the app.
  - Box firmware-update screen: its own, the logo square flashing orange, the percentage received below
    (`showUpdatingScreen` / `updatingScreenStep`).

- **2026-12-09 (fluid motion), `feat/sync-songtext-gifs`, app only:** Emil Kowalski's `apple-design` skill installed
  (`.agents/skills/apple-design`, linked for Claude as `apple-fluid-motion` because the HIG reviewer already uses
  the name `apple-design`). Applied: `FluidSpring` (critically damped springs in Apple's response / damping terms,
  Apple's momentum projection, rubber band, velocity handoff) and `EdgeSwipeBack` in ThemeComponents. Settings (on
  its first page only) and the Library now close with a swipe from the left edge: the page follows the finger, Now
  fades in under it, a flick closes it, a short drag springs back at the finger's speed. Song details / Aa / colour
  wheel / align picker use the springs instead of fixed-time fades.

- **2026-12-09 (owner's list 2), `feat/sync-songtext-gifs`, app + firmware, no BLE wire change:**
  - Aa: the button flips at once; taps while the last change is landing queue (odd number = one more switch), like
    the photo flip (`pressSongTextButton`). Words off now fade at the Fade speed set now (firmware takes `fadeMs`
    from the total-0 message).
  - Settings' top card: the song's title / artist and small playback controls beside the box, to skip while
    customising.
  - Song details: the preview plays the box's transitions on a song change (`ArtStage` with the box's picture);
    Where tiles show the cover on the box; Stays for from 1 s; top / bottom bands dim too (30-100 %, 100 = solid,
    `songTextBandDim`, sent as the existing `dim` byte the board already blends with).
  - Colour squares: one tap opens the wheel inside the panel (no sheet, nothing dimmed); song colours get a
    brightness slider.
  - Transitions: the player only fades under Settings (its scale moved the cover's landing spot mid-flight);
    Live from Settings is laid out and built under Settings first, then the cover flies to its corner.

- **2026-12-09 (owner's list), `feat/sync-songtext-gifs`, app + firmware, no BLE wire change:**
  - Timed title / artist wait for the green light: the app asks for 1300 ms (was 1000) and the board also holds a
    START while `ledMode == LED_DONE` (`st2TimedTick`).
  - Faster song changes: timed words are now sent right after the cache check, not before it (they were up to 15
    replied writes ahead of every check). Words that stay (Aa, or Song details open) still go first, with HOLD.
  - Aa in step: every write with response goes through `writeAcked`; the app's copy of the words changes only once
    the box has answered the last packet of the words message (at most 1.5 s), not on the tap.
  - Song details shows live on the box: while the page is open the words stay up with the settings being edited
    (`setSongTextPreview`); edits are sent one at a time, once the box answered the last (`refreshSongTextSoon`).
    Leaving the page takes them away; the start-of-song flash is not repeated for that song (the end one still is).
  - Song details redesigned: one "When it shows" choice (Off / Start / End / Both / Always; Always = Aa), picture
    tiles for Where and Colours, icon Align picker, Dim, Fade. The Settings row says "Always" when Aa is on.
  - Transitions: Live -> Settings no longer switches Live off while the cover flies (done 0.85 s later, unanimated,
    while the player is hidden); the flying copy stays until the spring settles; Settings leaves by fading only.
  - GIFs from the camera roll: the GIFs tab picker takes videos and GIFs; a moving GIF picked there or on the Photos
    tab plays as a GIF, is kept on the box's card and is listed in Saved on your box (`AnimationPrep.fromOwnGIF`).
  - Device checks: see VALIDATION_CHECKLIST "Song details live, Aa sync, camera-roll GIFs (2026-12-09)".

- **2026-12-06 (owner's list 2), `feat/redesign`, app only:** the big square's glyph is a real morph
  (`MorphGlyph` in CrayonShapes: photo hills -> play halves / pause bars). Problems sit on the song bar's line
  (`songLineNote`: "Not connected to your box" steady; Spotify errors held 4 s) and nothing under the controls
  appears any more. Text page: four tabs (Size, Font, Words, Background) open one at a time, Recent folds, so it
  fits without scrolling; Background can be a photo (`TextBackgrounds`, saved with the message). Song name: the Aa
  square and the title tap are always offered (were hidden until the board said `CAPS:songtext`, i.e. until the
  1.36 firmware is flashed); the app's cover shows the band at once, the box after flashing. Device checks: morph
  both ways while playing and paused; unplug the box (line under the status says so, nothing jumps); Text page
  fits on an iPhone without scrolling, photo background reads; Aa on/off.

- **2026-12-06 (owner's list), `feat/redesign`, app only:** song name band picked: bottom, words right-aligned,
  title 24 px (smaller only for long titles, min 15), artist 0.72x, band as tall as the lines need up to 120 rows
  (Figma 11, "PICKED"). Settings' box card keeps the old picture until the box starts drawing the new one (it
  showed the new one, flipped, then showed it again). GIF from a video: the picker asks for QuickTime / MPEG-4 /
  any movie, fixes odd file extensions, falls back to the raw bytes, and shows the reason if it still fails. Live:
  the log and lists start building 0.45 s after the switch into Live (the first frames were choppy from Now and
  from Settings). Text page: drag the words on the preview to move them (kept on the square, saved with the
  message, "Centre" resets). Device checks: band on long / short titles; Settings flip shows old -> transition ->
  new once; make a GIF from a few videos (camera, screen recording, downloaded); Now -> Live and Settings -> Live
  smooth; move text, show it, reopen it from Recent.

- **2026-12-06 (song name), `feat/redesign`, BLE 1.36 (owner-approved):** the song's title and artist over the
  cover on the box and on the app's cover. The app lays the words out (`SongText.swift`) and sends a 1-bit band mask
  (cache characteristic, magic 0xCAC4E1F2, tagged with the cover's key); the board paints it on the panel only
  (`songTextApply` in loop(), dropped by any new picture). Switched by the new Aa square beside the title on Now or a
  tap on the title / artist, remembered (`songTextOn`). Built default: band in the board's day / night, bottom;
  Figma section 11 has the options (band bottom / top, night / day, on the art) for the owner to pick. Also: the
  photo square now turns into play / pause (one button, the theme's swap motion), and the hint reads "On your box ·
  tap to go back". Firmware builds; not flashed. Device checks: toggle on, skip songs (band follows each new cover,
  never on the wrong one), cache hits too; a photo or GIF never gets a band; day / night switch recolours it; long
  titles wrap between words and stay legible; toggle off restores the art exactly.

- **2026-12-06 (launch intro), `feat/redesign`, app only:** the intro's logo now really flies to the header's
  top-left corner. `LaunchIntro.run()` read `target` from the view as it was at launch (before the header
  reported its logo frame), so it always faded; it now reads `hasLanding` state kept in step with `target`.
  The flight uses the keychain-to-Settings glide (spring 0.55 / 0.9). The header logo's inner square lands white,
  then fades to the status colour 0.3 s later (`BrandMark.lit`: green connected, flashing blue looking, red on a
  failed send). Device checks: cold launch with the box on (lands, square turns green) and off (turns flashing
  blue); setup / first launch still fades; Reduce Motion fades.

- **2026-12-06 (big screens + spins), `feat/redesign`, app only:** big screens fit without scrolling. Settings,
  its pages (`BoxSubpage`) and Stats put their sections side by side (`PageColumns` in ThemeComponents: as many
  300 pt x UI-scale columns as fit, up to 3, reading order, balanced); iPad portrait 2, landscape 3; phones and
  Pro Max stay one column. Pages may go 1200 pt x scale wide (`ArtMetrics.maxPage`); Now, setup and sign-in keep
  the 600 pt column. Photo/GIF/transition grids are adaptive (100 pt minimum), so wide sheets show more across.
  Scroll views no longer bounce when the page fits (`bouncesOnlyWhenNeeded`, iOS 16.4+). The Start-up picture
  note is inside its section so columns don't split it. The photo/song flip now spins for the whole transition
  (cap 12 s, was 2.5 s) and turns more times on long ones: about one turn per 0.9 s, 1-8 turns. Figma section 10:
  iPad Settings portrait in 2 columns, new landscape frames in 3. Device checks: iPad/Mac Settings, Light,
  Advanced, Stats fit with no scrolling; iPhone pages unchanged; a slow transition spins several times and lands
  when the box finishes, a quick one spins once.

- **2026-12-06 (side-chat requests), `feat/redesign`:** the box's flip turn now lasts as long as the board's
  transition (`TRANSITION_START` expectedMs, 0.4-2.5 s, timed ease-in-out; owner wants to see how it looks).
  `ANIM_LOOP` goes out only while the app is on screen (status-light write's last byte, `appOnScreen`; reset on
  disconnect). LED confirmation / connected green is pure `#00FF00` (was `#1DB954`, read teal), app mirror too.
  The GIF tag at the cover's top left was removed in the side chat (landed in ec641cb). Device checks: flip a
  photo with a slow transition and with a quick one (the turn ends with the transition); background the app
  during a GIF (no wakes; Live log shows no ANIM_LOOP until it is back); the done pulse is clearly green.

- **2026-12-06 (latest), `feat/redesign`, BLE 1.35 (owner-approved):** GIF loop sync. The board notifies
  `ANIM_LOOP:<ms>` at a GIF's start and every loop (`animNotifyLoop`); the app restarts the cover's copy and
  plays it at the measured loop length (`BLEManager.animLoopCount` / `animLoopSeconds` → `ArtStage` →
  `AnimatedImageView.restartKey` / `loopSeconds`). Board night screens: the mono line is white, no grey
  (`BOX_NIGHT_SUB`, and `BoxScreenMirror` in the app). Firmware builds; not flashed. Device checks: a 240 px
  GIF (15 s) and a short one stay frame-matched with the app over several loops; replay and SD GIFs too; the
  boot / searching screen's small line is white on night, grey on day.

- **2026-12-06 (later), `feat/redesign`, owner's list (app + firmware, no BLE protocol change):**
  - Rows (`BoxRow`) put the value under the title when both don't fit (setup's "While a song plays ·
    Match the cover" was cut off).
  - First launch: day or night follows the phone's appearance (`SpotifyDisplayApp.init`, only while
    `uiDark.box` was never set).
  - **Firmware:** a new song colour (wheel drag, swatch tap) or new fade colours no longer restart the
    song light's fade-in; the LED glides to the new colour (`ledGlide(..., LED_SONG_GLIDE_MS)`, 300 ms).
    Builds with PlatformIO; not flashed.
  - Transition swipe deck: the live card plays a full 240 px render (`TransitionRenderOptions.hiResPreview`,
    `TransitionPreviewStore.requestHiRes`, two kept); the card underneath shows the real cover A.
  - "Back to the music" is gone: while a photo or GIF is up, play/pause shows a photo and takes the box back
    to the song (`PlaybackControls.photoUp`).
  - Text and QR colours: basic colours five to a row like the light palette (`ScreenPalette.basics`), then a
    wheel square with your own colour (kept per grid, `screenCustomColour.<label>`; tap to use it, tap again
    or hold to change it; the wheel gains a brightness slider for screen colours).
  - Settings' small box plays the board's transition frames while a flip draws (`MirrorScreen`).
  - Faster taps: play/pause flips at once and rapid taps send only the latest (`SpotifyManager.setPlaying`);
    rapid skips share one catch-up poll; the press feel is a short spring and the glyph swap a light blur.
  - Figma: Now photo/GIF frames show the photo button; Text and QR colour grids redrawn.
  - Device checks: setup Done page readable; fresh install in light mode opens in day; drag the wheel in
    One colour and watch the LED glide (no dark restart); swipe deck card sharp; photo button returns to
    the song; Text custom colour saved and reused; Settings box flip plays the transition; spam play/pause
    and skip on Now (no flicker, ends in the last state).

- **2026-12-06, `feat/redesign` (after d3c085a, NOT committed yet, app only):**
  - Light colours: the inline colour wheel is now the last palette square (a small wheel; outlined with the
    picked colour in its middle when the colour is not a preset). Tapping it pops up the full wheel
    (`LightWheelSquare` → `LEDColourWheelSheet`). Presets sit five to a row, so the wheel square fills the
    second row. This applies to setup and to Settings › Light (one colour and fade).
  - Setup's light steps use short cards (swatch and name on one line, `\.lightCompact`) and no panel headings,
    so every choice fits above Continue on a 6.3" phone without scrolling. The longest is song › Fade, which
    ends at 633 of 702 pt. On an SE it can still scroll; Continue stays pinned.
  - Bigger screens size up (`UIScale`, ContentView, read from the whole window so the keyboard never changes
    it): ×1.08 on Pro Max and the Duo closed, ×1.2 on iPad and Mac, capped at height ÷ 700. It scales the
    themed text, the margins, the column cap (600 × scale), the header squares and logo, and the playback
    controls. Every other page's fixed sizes scale too (2026-12-06: icon and row heights, squares, cards,
    thumbnails, `.system(size:)` icons, via `@Environment(\.uiScale) private var ui`); left at 1x on purpose:
    the launch intro, the setup logo and the Settings box card (they hand off to fixed-size flights), and the box mirrors.
  - Figma: section 1's light frames redrawn (short cards, wheel square, 852 tall with Continue in place).
    Section 6's Light frames have the wheel square. Section 10 redrawn with the scale, and the iPhone Duo
    added: 466×678 closed and 951×669 open (Figma's own presets).
  - Device checks: the wheel square opens the popup, and a colour picked there updates the box light and
    outlines the square. Both light steps fit above Continue on a 6.3" phone. On a Pro Max, iPad and Mac,
    text, header and controls are bigger and nothing is cut off. Typing (Text page) on iPad does not resize
    the UI.
- **2026-12-06, `feat/redesign` (after 25554eb, committed as c931756; Figma follow-up after it):**
  - Glow beside the box only, top to bottom of its left and right sides (`SideGlow`: bars past the case, blur
    masked to the case height). Figma matches.
  - QR: the New QR code preview shows an example code until a link is typed, drawn like Figma 23 (as the box
    shows it, full strength, logo in the middle) with "EXAMPLE" under it (Figma's QR · New frames match, fixed
    after c931756); Style is
    Classic / Invert (one button that swaps code and background, lit while inverted). Figma matches; its colour
    rows redrawn as the app's 24-colour `ScreenColourGrid`. Figma archive deleted (owner).
  - All devices (owner: iPhone sizes, iPad, Mac): `TARGETED_DEVICE_FAMILY = "1,2"`,
    `SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD = YES` (gen_xcodeproj.py, regenerated). Info.plist: iPhone portrait
    only, iPad all four orientations. The app is one centred column at most 600 pt wide (`ArtMetrics.maxColumn`,
    ContentView). Cover cap by width (`ArtMetrics.cap`): 316 up to 6.3" phones (unchanged), 380 Plus / Pro Max,
    460 iPad / Mac; still at most 45 % of the height (SE smaller).
  - Figma, done after c931756 through the browser (the MCP's Starter limit ran out): new section
    "10 · Screen sizes" (Now on SE, 6.3", Pro Max, iPad portrait + landscape, Mac window; night + day, box per
    `ArtMetrics`), and the Now frames' box redrawn at the code's size (267 pt on a 393 pt phone).
  - Device checks: SE, a Pro Max, an iPad (both orientations, Split View / Slide Over), a Mac (needs a signed
    build: the unsigned IPA cannot be installed on a Mac).
- **2026-12-06, `feat/redesign` (after 015d91a, committed as 25554eb):**
  - Board intro = the app's: logo and "the box" in ink, only the small square turns through the rainbow (2.5 s a
    turn, 85 % saturation) for 1.1 s, then eases to ink over 0.35 s; the LED shows the same colour (gamma-decoded).
    With no phone it then moves into the searching screen (`bootToWaiting`, frames composed in `composeBuffer`).
  - Box screens draw through `boxFillRect` / `boxBlit` / `boxFillScreen`, which can target a buffer (`boxCanvas`).
    `runTransition` with no cover up uses the board's own screen as the old frame (`renderBoardScreenTo`) and sends
    `oldBlack` 0; the app renders the same screen (`BoxScreenMirror.frame565`) and clears its mirror at
    `TRANSITION_START`, so the first cover after connecting plays the same transition on both. BLE_PROTOCOL.md notes it
    (no format change).
  - App: not connected = black screen (`BoxScreenKind.off`), since the box may be unplugged.
  - LED colours in the app are what the LED emits (`StripColors.led`: linear PWM -> sRGB, full brightness;
    near-white is black on day pages): status line, bar and glow.
  - Photo/song flip: the card behind changes when the board's transition starts, not at the tap; taps during a flip
    are queued (two cancel).
  - Live transfer details start at the row's left edge; labels no longer wrap.
  - Figma: "8 · Light (redesign)" frames 80:4 (overview), 80:61 (while a song plays), 80:95 (while a cover loads).
    Not built yet: awaiting the owner's OK.
  - Then: Text (words, background) and QR colours come only from `ScreenPalette` (24 colours snapped to RGB565, so
    the box draws them flat, no dithering) in a 6-a-row grid (`ScreenColourGrid`). Scrolling the Library / QR
    pages keeps the keyboard up; tapping off the field closes it. The glow is part of the box (Live, the flying
    copy and the Settings card carry it; `BoxUnit.glow`). On a photo/song swap the box spins once when the board's
    transition starts, so the transition plays while it turns (`flipTurns`, shared with the Settings card through
    `CoverFlight.turns`). Wheel-picked light colours show as the LED shows them (`StripColors.chosen`).
  - The picture peeking out behind the box is gone everywhere (Now, Live, the flying copy, the Settings card);
    the tap swap and the box's flip show the change (`PeekCard` is no longer drawn).
  - Then (BLE 1.34, owner-approved): song light "Fade" (`SongLight.fade`, mode 4): 1-6 colours after the loading
    gradient in the ffe6 write, 3 s each on the board (`ledSongFadeColour`, shared `ledFadeThrough` with smoothstep;
    the loading gradient uses it too). App: Light page "Fade between colours" with the same colour panel as the
    loading gradient (`fadePanel`); the glow holds the first fade colour. Firmware builds.
  - A tap on a GIF on the cover now goes back to the music like a photo (it only replayed); replay is the ↻ square.
  - Figma: song page 82:2 (option cards, Fade), loading page 82:59 (same cards), "9 · Onboarding" 84:4-84:361
    (welcome, connect, Spotify, light while loading, light while playing, transitions swipe + list, done; per-step
    skip + Skip all; first launch only, replay from Settings). Onboarding not built yet.
  - Figma reorganised into sections 0 Brand, 1 First launch (intro + onboarding, 31b/32b Fade colours),
    2 Now playing + Live, 3 Transitions, 4 Library, 5 Settings, 6 Light, 7 On the box, Archive. Settings frame
    redrawn to the app's rows (old one archived); added Spotify page, saved-item deck, Live transfer details,
    colour wheel, QR colours, brightness sheet, Advanced "Set up the box again". Prototype links wired; flows
    "First launch", "App · night", "App · day".
  - Then (BLE 1.34 widened, owner's request): loading colour 14 = None (no loading light; the song light or dark
    stays, the green "done" still shows) and two rainbow speed bytes after the fade colours (loading in 100 ms
    steps, song in 1 s steps, 0 = default; app sends Slow / Normal / Fast = 16/8/4 and 16/8/4). Firmware builds.
  - App: the light choices are cards (`LightChoosers.swift`: `SongLightChooser`, `LoadingLightChooser`) used by
    Settings › Light and onboarding. One colour = 9 presets + colour wheel; Fade = up to 6 colours (+, Remove,
    presets and wheel change the outlined one); Rainbow = Slow / Normal / Fast (`RainbowSpeed`); None (loading).
  - Onboarding built (`OnboardingView.swift`, shown once after the intro: `onboardingDone`): welcome, connect
    (looking for your box → connected), Spotify, light while a cover loads, light while a song plays, transitions
    (swipe deck or list), done. Per-step "Skip this step", "Skip all", back. Settings › Advanced › "Set up the box
    again" shows it again. Existing installs see it once after updating.
  - Figma regenerated from the code (2026-12-06): every screen night + day in sections 1 First launch (every light
    choice), 2 Signed out, 3 Now (every status line state), 4 Live (All / Less / open transfer), 5 Settings (+ Spotify,
    sign-out alert, Advanced, Stats, Saved, deck, Clear sheet, Transfers), 6 Light, 7 Transitions (list, More, swipe,
    all done), 8 Library (Photos, select, GIFs, GIPHY search, trim, QR list/new/saved, Text), 9 On the box. 555
    prototype links; flow starts "First launch (night/day)", "Returning: Now (night/day)", "Signed out"; a "Map" note
    above. Earlier hand-drawn frames moved to the Archive section.
  - Device checks still owed: GIF tap returns to the music; song Fade; loading None; rainbow speeds (both); the
    smoothstep loading gradient; onboarding end to end (incl. Skip all, Set up again, light preview on step 4).
- **2026-12-06, `feat/redesign` (after b93ae74, NOT committed yet):**
  - Board: after the boot rainbow the waiting ("searching") screen is drawn only if no phone connected; on a
    connect with no cover up the logo (boot screen) shows, and "play something" only after 1.5 s with no cache
    check or transfer under way (`readyScreenStep`, `READY_SCREEN_DELAY_MS`). No BLE change.
  - App mirrors the board: `BLEManager.boardShowsPicture` (cleared on connect/disconnect, set by DRAWN /
    CACHE_RENDERED / SUCCESS, 10 s fallback); until then the cover spot shows the boot screen (`BoxScreenKind.boot`).
  - The whole box (case, cover, picture behind) flies to Settings as one piece (`BoxUnit`, drawn at 300 and
    scaled); the Settings card shows the same box with the picture behind; tapping its box flips it (same as
    tapping the cover on Now); the rest of the card opens Saved on your box. Settings pages use the iOS 18 zoom
    transition from their row / the box card (`zoomSource` / `zoomDestination`; plain push on iOS 16-17).
  - Live keeps the case around the small cover. Opening Settings turns Live off, so closing it lands on the main
    screen.
  - Live's full transfer list: rows are short (time, badge, size, KB/s); tap one for every detail (phases, bytes,
    speed, transition, background, error, date).
- **2026-12-05, `feat/redesign` (after 91501e6, NOT committed yet):** Settings move on one soft spring (player
  scales to 0.96 and fades, Settings rises, cover glides); the box card shows the cover inside the keychain case
  (`KeychainHousing`, 64 pt) instead of a grey frame; header: while Settings is open the gear is selected and Live
  never is; Saved on your box: a tile's picture grows into a file-info card over a dimmed page (`SavedItemCard`,
  `matchedGeometryEffect`, no sheet), rows Kind / Created / Last shown / Times shown / Last load / Size / Key /
  Path, dates `M/d/yy h:mma` ("12/6/27 11:32pm"), no transition row; white loading colour shows as #111111 on a
  day page; green done: firmware LED_DONE rises 200 ms, holds full green 500 ms, then fades over 600 ms into the
  next colour (app strip mirrors it: rise 0.2 s, hold 0.7 s). Firmware builds; no BLE change.
  Then: the saved-item card became a swipe deck (`SavedItemDeck`): left = next, right = previous (rubber band
  at the ends), the neighbour shows underneath like the transition swipe deck, "3 OF 48" on top, ‹ › buttons;
  the grid scrolls to the top card underneath so closing flies the picture back to its tile. Card is compact
  (112 pt picture beside the title, file rows below) so it fits without scrolling. Live's expanded transfers:
  each row adds the phase/transition line and a right-hand KB/s column ("CARD" for a cache hit).
- **2026-12-05, `feat/redesign` (after 4d46ba3, NOT committed yet, app only):** intro: the cover grows in and the
  words and controls rise as the logo flies (`introHidesApp`); Settings no longer uses the Live layout: the
  player fades, Settings comes in under the header and the cover flies into its box card (`CoverFlight`,
  `matchedGeometryEffect`); glow back (a `drawingGroup` clipped its blur); box a little bigger (0.45 of the
  height, max 316), title up, controls down; status line and bar use the LED's exact RGB (LED_RGB_*) and the
  status line follows the LED state for state; expanded transfers use dense rows whose pictures move from the
  short list; GIF tiles show only their length, bottom left; Text page: tapping off the field or scrolling
  closes the keyboard. No BLE change.
- **2026-12-05, `feat/redesign` (after 54adbc7, NOT committed yet, awaiting CI and device test):** board waiting /
  connected screens larger (60 px mark, 25 px title, 12 px mono) and the searching flash resyncs the panel window
  first (a stray blue line); song bar takes the status light colour; Settings opens with the Live layout move;
  Live's "All" expands in place; transfers show thumbnails (`TransferLogEntry.thumbID/thumbJPEG`); session log
  built only while Live shows; glow drawn once and scaled (smoother Live switch); Saved on your box tiles open a
  details sheet (first/last shown, times, last transfer, cache key, card path; `ShownCovers.Entry` new optional
  fields, recorded from the next showing). Launch intro: the rainbow stops on white, then the logo and "the box"
  fly into the header's top-left (`IntroTargetKey` reports the header logo's frame; `introCovering` hides it
  until the hand-off); fades instead when signed out or with Reduce Motion. Library GIFs tab laid out like Photos (add rows for video and
  GIPHY search, saved GIFs in a 3-column grid with Select; search opens in place). Now screen order from the owner's Figma: status line (text in its status
  colour, no square), the bar with white times right under it, then title and artist. No BLE change.
- **2026-12-05, `feat/redesign` (NOT committed yet, app only, awaiting CI and device test):** app intro from Figma
  "0 · Intro". Every launch shows ~1.6 s of the box's logo with a rainbow inner square (`LaunchIntro`). While the
  box isn't connected the cover spot shows the box's own waiting screen ("open the app", square flashing blue,
  `BoxScreenMirror`), with blue rings going out (`PulseRings`) and the title "Looking for your box"; connected
  with nothing playing shows its "play something" screen and "Found your box!". While nothing plays an "Open
  Spotify" button takes the controls' place, and Play opens Spotify when Spotify answers 404 (no device). The old
  `LookingBanner` and dashed `EmptyCover` are gone. No BLE change.
- **2026-12-04, `feat/l2cap` (BLE 1.32, awaiting CI and device test):** the app sends its clock on every
  connect (Cache characteristic, magic `0xCAC4E1F0`, Unix seconds + UTC offset); the board sets its time and
  TZ in `loop()`, so SD files stop being dated 1980 (owner). Old firmware ignores it. Script: checklist
  "Board clock from the phone".
- **2026-12-04, `feat/l2cap` (BLE 1.31, awaiting CI and device test):** full-size GIFs. New GIFs are 240x240,
  up to 192 frames (owner chose 15 s; then "0.80 + 15 fps": videos at 15 fps, so 12.8 s full rate, a 15 s clip
  at ~12.8 fps), frame JPEGs at 0.80. Board: `CAPS:anim240`, animPacked
  4.5 MiB (`ANIM_MAX_PACKED`), ANIM_MAX_FRAMES 192; 240 px JPEG GIFs are "streamed": decoded in order into one
  slot, one frame ahead (`animStream`, `animSlotFrame`), held still while a new GIF overwrites their JPEGs.
  App: `KeychainAnimation.side` is per GIF (old saved 120 px GIFs still work), 240 GIFs only to `anim240` boards,
  saved 240 video GIFs keep only the delta JPEGs (`KeychainAnimation(deltaPayload:)` rebuilds the frames).
  Covers' JPEG quality 0.88 → 0.95 (owner: ".90 or .95"). Script: checklist "Full-size GIFs + JPEG quality".
- **2026-12-04, `feat/l2cap` (BLE 1.30, L2CAP Phase 2, device-confirmed by the owner: transfers at 60 KB/s and up):** images over an L2CAP
  channel. Board: `CAPS:l2cap:129`, server on PSM 0x0081 (SDU 5000), records `[kind][len u16][bytes]` put back
  together on the host task and fed to `imageWrite()` (the old ffe3 callback body, shared with GATT); a bad
  record sends `L2CAP:error`. App: `L2CAPLink` (streams), `BLEManager.sendOverL2CAP` (whole records only; a skip
  finishes the record on its way), refilled on stream space, `RX:` and heartbeats; GATT fallback on any channel
  failure. Script: `docs/VALIDATION_CHECKLIST.md` "L2CAP image transfers".
  First device run (same day): the phone opened the channel (peer MTU 1251) and ~20 covers and prefetches went
  over it at 60-74 KB/s (GATT: ~45 app open, 13-16 closed), no errors. Found on the way, from the NimBLE port: a
  phone that connected during boot and dropped during the first transition left the board not advertising
  (loop() never saw the connection; NimBLE's own restart was off). Fixed: `advertiseOnDisconnect(true)` and
  loop() counts disconnects (`bleDisconnectCount`) instead of comparing two flags.
- **2026-12-04, `feat/l2cap` (L2CAP Phase 1, firmware only, awaiting device test):** the firmware's Bluetooth
  stack moved from the core's Bluedroid to NimBLE-Arduino 2.6.0 (`platformio.ini` lib_deps), as the first step
  of `docs/L2CAP_PLAN.md`. Same GATT table, UUIDs, properties, advert (UUID in the advert, name in the scan
  response), messages and timing: no BLE protocol change, the current app and Python sender should work as
  is. The GAP handler now reads NimBLE events (PHY, data length, connection interval), MTU changes are
  logged as they happen (`BLE: MTU now …`), and boot prints the board's Bluetooth address. 14.5 KB less RAM,
  396 KB less flash. Phase 2 (images over L2CAP, BLE 1.30) waits for this to pass on the device. Script:
  `docs/VALIDATION_CHECKLIST.md` "NimBLE port".
  First flash (same day): the current app connected by itself (15 ms, 2M, DLE 251, MTU 293) but every new song
  went raw: NimBLE's argument-less `notify()` reads the value only when a buffer is free, so the stats reply's
  burst of `CAPS:` lines collapsed and `CAPS:jpeg` was lost. Now every notify goes through `bleNotify()` (sends
  that value's own bytes; loop() retries up to ~50 ms, the host task never waits) and NimBLE has 48 buffers
  instead of 12. Second flash: JPEG covers again, no dropped notifies. One `Cache write failed image=65536` in
  9 saves (save code unchanged; watch whether it repeats).
- **2026-12-04, `feat/jpeg-transfer` (BLE 1.29, awaiting CI and device test):** background sends. The board
  notifies `RX:<bytes>` every 2 KB of a transfer (`CAPS:rxcredit`, from `loop()`); a backgrounded app wakes on
  each and refills iOS's write-without-response queue instead of paying one replied write per round
  (`BLEManager.awaitBoardProgress`; Live log adds `K board wakes`). Same day, firmware only: covers in 256
  subfolders `/cache/XY/`, index is a growing PSRAM hash set (no cap; old layouts ignored, Clear cache
  deletes them), missing subfolders made while idle (a new folder cost ~540 ms per save). Script:
  `docs/VALIDATION_CHECKLIST.md` "BLE 1.29" and "Cache subfolders".
- **2026-12-03, `feat/jpeg-transfer` (BLE 1.28, awaiting CI and device test):** GIF frames after the first
  carry only the changed rectangle ("ANIM" format 0x03, `CAPS:animdelta`; shared-core
  `tx_dither_bayer_rect`; app `AnimationPrep.changedRect`). Video GIFs can be kept on the board's SD card
  (`CAPS:animcache`, lookup `0xCAC4E1EF` + MD5 key, `/gif/<key>.anm`, saved 8 KB at a time between frames,
  max 64, cleared with the cover cache). GIPHY GIFs are still never stored. The GIF text pill over the app's
  cover is gone (status line only). Not tested on hardware.
- **2026-12-03, `feat/jpeg-transfer` (BLE 1.27, awaiting CI and device test):** covers go over BLE as a
  240x240 JPEG (quality 0.88) when the board says `CAPS:jpeg`; the board decodes with the S3 ROM's TJpgDec
  and Atkinson-dithers with the new shared-core `tx_dither_atkinson`, then draws/saves as before. The app
  makes its mirror frame the same way (`ImageProcessor.convertToRGB565`, `JPEGSidecar`; `FrameCache` moved
  to `frames.v2` and keeps each JPEG). Fallbacks: `ERROR: JPEG…` → deflate for the connection; old firmware
  → deflate/raw. GIF frames too (`CAPS:animjpeg`, "ANIM" format 0x02): one JPEG per 120 px frame, the board
  decodes and Bayer-dithers (`tx_dither_bayer`) into the 1.25 buffer layout. Then: JPEG GIF frames decode
  as they play (only frame 0 before the first draw; `animEnsureFrame` / `animDecodeAhead`), and the status
  line + cover pill show a GIF's real send percentage. GIFs stay 120x120 (owner). App fix: on quick skips the
  app's cover could flash an older song (board fine): a cache hit's late picture was dropped once a newer
  song was requested, so `boardFrame` / the cover stayed one song behind. Now keyed to the newest
  `TRANSITION_START` (`transitionStartGen`, `boardFrameTask`; the mirror waits for a late old frame,
  `TransitionMirror.provideOld`). Firmware builds; Swift only CI compiles. Script: `docs/VALIDATION_CHECKLIST.md` "JPEG covers".
- **2026-11-24 (latest), `feat/gif`:** merged `feat/startup-picture` (photo stars + start-up picture), added
  GIF Recent + stars (`GifLibrary`), starred GIFs in the start-up pick, iOS video trimmer (max 15 s, up to 72
  frames), send-time estimate on the cover, mirror diagnostics. Open question: the owner saw no app-side
  transition for a new GIF; the code path looks right, so a Live-log line was added to catch it.
  Script: `docs/VALIDATION_CHECKLIST.md` "GIFs round 3".
- **2026-11-24 (later), `feat/gif` (BLE 1.26):** GIF replay from the board's memory (cover <-> GIF flip
  like photos), Bayer dither for GIF frames, "GIFs take a little longer" note on the cover, GIPHY taps fixed
  (UIKit image view swallowed them), light style moved to Settings > Advanced, the app's GIPHY key built in by
  CI from the `GIPHY_API_KEY` secret (customers never paste a key), and the firmware clear-cache fix (it
  never deleted anything). Script: `docs/VALIDATION_CHECKLIST.md` "GIFs round 2".
- **2026-11-24, `feat/gif` (BLE 1.25, awaiting CI and device test):** GIFs. Photos page gains a GIFs tab:
  GIPHY search (owner's own key, Settings or the tab; nothing stored, GIPHY's terms) or 4 s of one video
  from a chosen start. 120x120 frames, stretched, no dither, max 48, one deflated "ANIM" transfer; firmware
  keeps them in two 2 MB PSRAM buffers and loops them in `loop()` (`animTick`), never on SD. The app's cover
  plays the same frames (`BLEManager.playingAnimation`). Shared `writeTransfer` now carries covers, photos
  and GIFs. Firmware builds with PlatformIO; Swift reviewed twice (ECC) but only CI compiles it. Script:
  `docs/VALIDATION_CHECKLIST.md` "GIFs". The start-up picture (starred photos) is a separate branch,
  `feat/startup-picture`; both touch `PhotoLibrary.swift`, `SettingsView.swift` and `BLEManager.swift`.

- **2026-11-22 (later), `feat/faster-transfer`, builds #48-#62 (BLE 1.15-1.18), all pushed, last firmware
  flashed:** build-46 transitions merged into the shared core, 0.4-1.3x speeds, swap Card Flip, photos cached
  on the card, `DRAWN` pop-up timing, new-song LED / app-line colours, per-track cache/new rule, separate
  nerd/normal layouts, white waiting screen fix, build number in Settings. **Paused mid-way by the owner:**
  lighting, cache/new/hit and the nerd layout are still being worked on (see `PROJECT_STATUS.md`
  "In progress"). Nothing verified on the device yet; script: `docs/VALIDATION_CHECKLIST.md` "2026-11-22 session".
- **2026-11-22, `feat/transition-picker-stats-upload` (BLE 1.12, awaiting device test, uncommitted):** transition on/off picker with live examples (mask sent to the board), fresh draws now announce `TRANSITION:`, the app cover replays the board's announced effect, stats moved from a sheet to General/Live pages on the main screen (Live has a terminal log), photo upload (display-only `0xFD`, not saved to SD, pauses Spotify). Firmware compiles with PlatformIO; the Swift side has NOT been compiled (no Mac) — run the CI `ios` job first. Test script: `docs/VALIDATION_CHECKLIST.md`.
- **2026-11-22, `feat/faster-transfer` (BLE 1.11, awaiting device test):** deflate-compressed frames, 7.5–15 ms interval + 251-byte DLE request, 5-song prefetch. Old behaviour and rollback steps: `docs/ROLLBACK_FASTER_TRANSFER.md`; pre-change code is tagged `backup/pre-faster-transfer`.
- **Info.plist:** `UIBackgroundModes` → `bluetooth-central`.
- **BLEManager:** Core Bluetooth state restoration (`CBCentralManagerOptionRestoreIdentifierKey`, `willRestoreState`, reconnect / rediscover services), `UIApplication.beginBackgroundTask` for the full `processTrack` scope, cancellable 8 s post-chunk `SUCCESS` timeout.
- **ContentView:** `scenePhase`-aware copy about limited background Spotify updates + always-visible expectation line.
- **SpotifyManager:** Display failure cooldown (same track), short global backoff after any display error, and `lastSentToDisplayTrackId` when a transfer completes after the UI track has already changed (avoids 1 Hz resend loops).
- **Firmware cache (`src/main.cpp`):** startup in-memory cache index, versioned cache filenames (`v1_*.bin` with legacy fallback), atomic temp-write + rename, CRC corruption counters/recovery deletes, deterministic clear flow with immediate count publish and timing telemetry.
- **BLE cache protocol usage:** firmware now emits cache telemetry messages (`CACHE_HEALTH:*`, `CACHE_HIT_MS:*`, `CACHE_MISS_MS:*`, `CACHE_CLEAR_MS:*`) while retaining `CACHE_COUNT:*` compatibility.
- **BLEManager clear cache:** waits for `CACHE_CLEARED` ACK before refreshing count (more reliable than fixed sleep).

## Build / tooling — known issues

- **`swift build`** from the terminal on this package may fail in restricted environments (e.g. Cursor sandbox: `sandbox_apply: Operation not permitted` when compiling `Package.swift`). **Authoritative compile:** open the Swift package / Xcode project on your Mac and build for **iOS Simulator or device**.
- **`nw_connection_*` / UDP** lines in the Xcode console are usually **Network.framework noise**, not BLE failures, unless you also see real transfer errors in the app.

## What still needs verification (you)

1. **Device:** foreground connect, art updates, no spurious retry storms.
2. **Background mid-transfer:** start a non-cached send, background the app — transfer should often complete within the OS background budget (not guaranteed).
3. **Restore:** kill app or relaunch near the display — restored central path should reconnect or fall back to scan.
4. **Long lock / long background:** Spotify polling will **not** stay real-time; UI copy documents that — if product needs continuous updates, that is a separate design (e.g. BG refresh / different entitlements), not fixed by `bluetooth-central` alone.

## Current priorities (roadmap alignment)

1. **Cache-check latency reduction (firmware-first):** optimize SD lookup path in `src/main.cpp` (album-id-aware cache key path already lands from app side).
2. **Reliability fixes:** brightness writes must always apply on hardware, and cache-clear command must always apply + refresh count in app.
3. **Transfer stability:** continue reducing occasional timeout / unsuccessful transfer cases under rapid track changes.
4. **Scope guard:** iOS transition picker is intentionally de-prioritized for now (protocol support exists, UI can wait).

## Optional follow-ups if tests fail

- If timeouts persist: measure ESP32 serial from last chunk to post-process `SUCCESS`; tune the 8 s ceiling in `BLEManager.sendRGB565`.
- If restore misbehaves on a specific OS version: narrow `applyRestoredPeripheral` for `.disconnecting` / edge states.
