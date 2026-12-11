# Validation Checklist

Use this on a physical iPhone + ESP32 display before and after roadmap changes.
Last updated: 2026-04-15

## Song details start with the green light (2026-12-11)

- [ ] Aa on, play a new song: the words start fading in the moment the green light comes on (not after it), and the
      green light keeps animating smoothly while they fade.
- [ ] Same on a cached song (hit), and with "words at the start" (timed) instead of Aa.
- [ ] The phone's copy of the words appears at the same moment as the box's.

## Release gate (branch feat/release-gate, 2026-12-11)

Run the 10 device checks at the end of `docs/RELEASE_AUDIT.md` (pairing, `cachebench`, rapid skips, GIF skip,
double update start, power loss mid-update, no card, card pulled mid-save, brown-out, sign-in survives).

## Transitions at the panel's ceiling (branch feat/transitions-ceiling, 2026-12-11)

Wipe left/right, circular, diagonal (both) and four-corner now draw whole row runs instead of single pixels; CI
proved every step draws the same pixels as before. The rest of the core is unchanged unless noted in the commit.
- [ ] Serial monitor, type `bench`: every transition draws once and prints a `TXB` line; send me the whole list
      (worstStep near 23 ms = a full frame at 40 MHz, the ceiling). The cover comes back at the end.
- [ ] Those 6 look the same as before and finish quicker (they were the slowest "simple" ones).
- [ ] App: a garbled or unknown transition number never crashes the app (fuzz tested in CI; nothing to do on device
      unless something odd shows up).

## Faster covers + updates, app named "the box" (BLE 1.43, branch feat/fast-pipeline, 2026-12-10)

- [ ] Home screen name is "the box"; the Bluetooth permission text says "the box".
- [ ] New covers: serial `SUCCESS (drawn; the SD save follows …)` then `⚡ Processing: … save …ms (after ACK)`. Skip
      quickly through 5 new (not saved ahead) songs: every cover whole, no half frames, no old cover after a skip.
- [ ] Right after a new cover, skip back to it: it comes from the card (blue), not sent again.
- [ ] Queue prefetch: serial `Prefetch stored (not drawn), save …ms (after ACK)`; those songs then load from the card.
- [ ] Box update (Settings > Your box): Live log `update: … B handed to L2CAP`; much faster than before (time it).
      The box restarts on the new build. Unplug mid-update once: the box keeps the old software, a retry works.
- [ ] During the update the main screen's box shows "updating", KEEP IT PLUGGED IN, the orange flashing square and
      the percentage, and the line under it says "Updating your box  NN%".
- [ ] Song details on: photo -> song swap: on the app and the box the words come in as the light turns from green
      to the song's colour, never during the flip or the transition.

## Speed baseline: board step times (BLE 1.42, branch feat/fast-pipeline, 2026-12-10)

The speed work starts from numbers, so this build only measures (plus in-app skips are noticed ~50 ms sooner).
- [ ] New cover, app open: Live log shows `rx TIMES:new air=…,wait=…,dec=…,dith=…,draw=…,save=…,bytes=…` before
      `SUCCESS`; tapping that transfer in Live shows "Box: receiving … Box: save to card" rows.
- [ ] Cover from the card: `rx TIMES:hit look=…,load=…,draw=…` after `CACHE_HIT_MS`; the transfer shows the 3 rows.
- [ ] Nothing else changed: covers, transitions, words, lights, GIFs, photos as before.
- [ ] Skip tapped in the app: the new cover still arrives once (no double send, no old cover after it).
- [ ] **Baseline:** 5 of each, then send me the Live transfer details (or a screenshot of each):
  1. new cover, app open; 2. new cover, phone locked; 3. cover from the card (skip within the queue);
  4. a 240 px GIF (from a video, 10 s+; the serial line `Animation … frame 0 ready in …` too if the cable is on).

## Board clock from the phone (BLE 1.32, branch feat/l2cap, 2026-12-04)

- [ ] After connecting: Live log `tx      clock …`, serial `Clock: set from the phone, <today's date and local
      time> (UTC… min)`.
- [ ] Play a song not on the card yet, then put the SD card in a computer: that cover's file under `/cache/XY/`
      has today's date and time (files saved before this build keep 1980).

## Full-size GIFs + JPEG quality (BLE 1.31, branch feat/l2cap, 2026-12-04)

- [ ] Boot serial: `Animation buffers: ok, 4608 KB for GIF JPEGs`.
- [ ] A 15 s video GIF: the app makes it (192 frames), sends it (Live log size and time; serial `Expecting
      animation, 192 frames 240x240`), the keychain plays it full-size, sharp (no doubled pixels), loops cleanly
      back to frame 0, and its speed looks right (big full-screen changes may run a little slow: say how slow).
- [ ] A GIPHY GIF: full-size, plays.
- [ ] A saved (starred) 240 GIF from before a reopen of the app: shows again; a saved 120 px GIF from before
      this build: still shows (doubled, as before).
- [ ] Cover over a playing GIF, then the GIF again (replay from memory), and a video GIF from the SD card.
- [ ] Start a new GIF while one plays: the old one holds still while the new one arrives, no reboot.
- [ ] Covers at JPEG 0.95: look cleaner than before on gradients/text; serial cover sizes (`Expecting N bytes
      (jpeg)`) roughly 1.4-1.6x the old 15-40 KB, still well under 1 s over the channel.

## L2CAP image transfers (BLE 1.30, branch feat/l2cap, 2026-12-04)

- [ ] After connecting, Live log: `open L2CAP channel (PSM 0x81)` then `L2CAP channel open`; serial
      `BLE: L2CAP channel open (peer MTU …)`.
- [ ] New song, app open: Live log `… B on air in … ms over L2CAP`; serial `Image transfer complete … KB/s`
      well above GATT's ~45 KB/s (spike: 76).
- [ ] App closed / phone locked, 5 new songs ~10 s apart: serial KB/s far above 1.29's 12-16 (spike: 68). Covers
      complete, no half frames, no 8 s timeouts.
- [ ] Rapid skips with the app open and closed: the right cover ends up on screen, no `L2CAP:error`, no
      `ERROR`. Serial may show `clearing partial image receive state`; that is fine.
- [ ] Photo, GIF (GIPHY and video), startup picture: all go over the channel and draw.
- [ ] Bluetooth off/on mid-transfer, and a board reset: the app reconnects, reopens the channel, next song draws.
- [ ] iOS restores the app with the board on (app killed by iOS, not force-quit): channel reopens, covers draw.
- [ ] The first song after a connect may still go over GATT (the CAPS reply comes after it): fine.

## NimBLE port (L2CAP Phase 1, branch feat/l2cap, 2026-12-04, firmware only, no protocol change)

The board's Bluetooth stack moved from Bluedroid to NimBLE. The phone should notice nothing; run the whole
checklist below once on this firmware. Most likely to break, check first:
- [ ] Current app (no new build needed) finds the board, connects, and the first cover draws. Serial shows
      `BLE address: …` at boot: note it; it should match the address the board had before (app reconnects by it).
- [ ] Serial after connecting: `Connection interval 15.00 ms`, `PHY tx=2M rx=2M`, `Data length tx=251`,
      `MTU now … bytes` (iOS: ~185-517), and the app's Live `LINK:` line shows the same.
- [ ] Force-quit the app with the board on, reopen: it reconnects. Reset the board with the app closed: the app
      reconnects in the background (state restoration) and the next song draws.
- [ ] Cache hit, new song (JPEG), photo, GIF, startup picture, brightness, LED, transitions mask/speeds all work.
- [ ] App closed, 5 new songs: `RX:` wakes still happen (Live log `K board wakes`), speed like 1.29's 12-16 KB/s.
- [ ] Rapid skips, and turning Bluetooth off mid-transfer: no reboot (watch serial for `Guru Meditation` /
      stack overflow), right cover at the end, the board advertises again after the disconnect.

## BLE 1.29: board wakes the app (background speed, 2026-12-04)

- [ ] Stats show the board connected; Live log after a background send reads `… N acked + M fast, K board wakes, bg`
      with `fast` large and `acked` small (0-2).
- [ ] App closed, 5 new songs, each left playing ~10 s: serial `Image transfer complete … KB/s` well above the
      old 4-8 KB/s and build 127's 12-16 KB/s; StatsView "air" KB/s agrees. Covers complete (no half frames, no stalls).
- [ ] Rapid skip with the app closed: the right cover ends up on screen, no `ERROR`, no 8 s timeouts.
- [ ] App open: still ~45 KB/s, nothing changed.
- [ ] GIF and photo sends with the app closed still finish.

## Cache subfolders + faster lookup and save (2026-12-04, firmware only)

- [ ] Boot: `Cache: 256 subfolders found (<ms>)` takes well under a second (was 4 s), then a few seconds
      later `Cache index: <n> covers (subfolders read in <ms> of SD time)`; <n> matches the app's count.
      A song played right after boot is still a cache hit if it was saved before.
- [ ] Leave the board connected and idle: `Cache: made subfolder 00 while idle (~540ms, 1 so far)` …, then
      `Cache: all 256 subfolders exist` (~2.5 min). After that every new song's `Cache SAVE` is ~120 ms, not ~660.
      A song started during this waits at most one mkdir (~0.5 s).
- [ ] New song: `Cache lookup: 0ms` (was 665), `Cache SAVE: … (…ms)` well under 2 s. Cache hit:
      `Cache HIT: … (load: …ms)` well under the old ~700 ms.
- [ ] Clear cache in Settings: count goes to 0, the subfolders are empty (check the card on a PC), new songs
      save again.

## Background speed + link readout (BLE 1.28, branch feat/jpeg-transfer)

- [ ] Serial after connecting shows `BLE: Requested 15 ms connection interval` and a `BLE link: phy=2M,dle=251,
      int=15.00,mtu=…` line. Write down what it says (2M or 1M? 15 ms or 30 ms?).
- [ ] Settings > Lifetime stats shows the same line (e.g. `2M · 251 B packets · 15.00 ms · MTU 247 · writes 244 B`).
- [ ] Play 3 new songs with the app open, then 3 with the phone locked. In the transfer log compare the
      `ble … KB/s` figures and the `dl` / `cv` times; the locked ones are marked `bg`. Send me both sets.
- [ ] With the phone locked, a skip shows on the keychain about as soon as with the app open.
- [ ] Prefetch (10 songs): open Spotify with the app in the background and a queue of 10+ songs from
      different albums. Wait ~10 s after a song starts, then skip through them: most should be cache hits
      (blue light). Lifetime stats > "saved ahead (open …, bg …)" should count them. Note phone battery
      over an hour of listening compared with before.

## GIF delta frames + SD GIF cache (BLE 1.28, branch feat/jpeg-transfer)

Flash the firmware and install the CI build from the same branch. Keep `pio device monitor -b 921600` open.

- [ ] On connect the Live log shows `CAPS:animdelta` and `CAPS:animcache`.
- [ ] Send a GIPHY GIF with a still background: Live log says `… KB jpeg delta`, and it is smaller than the
      same GIF was before. Serial says `JPEG frames (delta)`. It plays with no smearing, stuck patches or
      blocks at patch edges; the app's cover matches.
- [ ] While it sends, the app's cover shows no text over it; only the status line counts up.
- [ ] Send a video GIF: Live phase says `gif: not on the keychain yet, sending…`; serial says
      `will save to SD`, then `GIF cache: saved /gif/<key>.anm` a few seconds later. The GIF keeps its pace
      while saving.
- [ ] Show a cover, then the same video GIF from Recent: serial says `shown from memory`. Power-cycle the
      board, show it again: `shown from SD`, with no transfer (well under a second plus the transition).
- [ ] Send a GIPHY GIF: no `GIF cache` lines on serial, no `/gif` file for it.
- [ ] Clear cache in Settings: serial says `GIF cache cleared: <n> files`; the video GIF is sent again next time.
- [ ] Skip songs quickly right after sending a video GIF: covers still draw right, nothing saved under a
      wrong key (the GIF from SD is the right one).

## JPEG covers (BLE 1.27, branch feat/jpeg-transfer)

Flash the firmware and install the CI build from the same branch. Keep `pio device monitor -b 921600` open.

- [ ] Serial at boot shows `JPEG receive: ok`; on connect the app's Live log shows `CAPS:jpeg`.
- [ ] Play a song the board has never shown: Live log says `tx image header … KB jpeg`; serial says
      `BLE: JPEG <n> bytes, decode <x>ms + dither <y>ms (ok)`. Write down n, x, y for 5 covers.
- [ ] Time a first play (skip to an unseen song) against `main` / the old build: is the cover on screen sooner?
- [ ] Look closely at 3-4 covers on the panel, especially dark gradients, skin and text: any blocks, smears,
      colour shifts or banding compared with the old build?
- [ ] The app's cover (mirror) and the panel look the same during and after the transition.
- [ ] Prefetch: after a few songs, upcoming covers are cache hits (blue) and look the same as fresh ones.
- [ ] Photos still send and show (they go as JPEG too).
- [ ] GIFs (also JPEG now): the Live log shows `CAPS:animjpeg` and `animation header … KB jpeg`; serial says
      `Animation <n> JPEG frames … decoded + dithered in <ms>ms (ok)`. Note the KB and ms for a GIPHY GIF
      and a 15 s video. Is it sent faster than before? Does it look the same (no blocks, no shimmer)?
- [ ] The app's cover animation matches the keychain. Cover tap replays the GIF from memory.
- [ ] A GIF starts on the keychain right after the transfer (serial: `frame 0 ready in <ms>ms`), and its
      first loop plays at normal speed (no stutter while frames decode). Try a 72-frame video GIF.
- [ ] While a GIF sends, the status line under the cover fills with the real percentage (no jump to 60%),
      and the pill on the cover counts up ("Sending GIF 42%"), then says the keychain is getting it ready.
- [ ] Send a GIF, then a song, then tap the cover: the GIF comes back from memory. Send GIF A, then GIF B
      over it, then a song, then tap: GIF B (not A) comes back.
- [ ] A starred video GIF from before this build still sends (deflated); a new one sends as JPEG.
- [ ] Old covers already on the SD card still load as cache hits.
- [ ] Rapid skip x10 and disconnect mid-transfer: no half frames, no stuck "Sending…".
- [ ] Song light on "album colour": after the green pulse the light fades straight into the NEW song's
      colour (never the previous song's first), for cache hits and new covers.
- [ ] Phone locked / app in the background (5+ songs): upcoming covers still arrive ahead (Live log
      `prefetch`, songs show as blue cache hits), and a new cover takes about as long as with the app open.
      Serial: `Transfer on a <n> ms link: asking for 15 ms again` shows up if iOS slowed the link.
- [ ] Green pulse: note when it is missing (keychain LED or the app's line? cache hit or new cover? right
      after a skip?).
- [ ] App cover on quick skips (songs already on the card, and new ones): it never flashes a cover from an
      earlier song before the new one; it always matches what the keychain shows.

## BLE transfer + track switching

- Connect display and confirm app shows `Display connected`.
- Start playback on Spotify and verify art appears on device.
- Skip tracks rapidly 5-10 times while transfer is in progress.
- Expected: no partial/corrupt frames, final frame matches current track.
- While transfer is active, power-cycle display or move out of range to force disconnect.
- Expected: display returns to waiting screen immediately and cleanly (no broken/misaligned waiting UI), then reconnects normally.

## Background behavior

- Heartbeat (protocol 1.7): with the display connected, lock the phone, wait 2+ minutes, then skip
  tracks from the lock screen or Control Center.
- Expected: display follows each skip within ~1–2 s while the phone stays locked, and keeps doing so
  after 10+ minutes locked. Serial monitor shows no errors; app shows no spurious sign-out on unlock.
- Also try with the app swiped to background (not killed) instead of locked. Note: force-quitting the
  app from the app switcher stops it entirely; iOS does not relaunch force-quit apps for Bluetooth.

- Start playback and lock the phone for 30-60 seconds.
- Unlock and confirm app reconnects/continues updates.
- Send one new track after unlock.
- Expected: no stuck transfer state; updates resume without app restart.
- While still on the same song, force a BLE reconnect (power-cycle display or move out/in range).
- Expected: current song is resent automatically without manually skipping tracks.
- Repeat disconnect/reconnect cycle at least 5 times in a row.
- Expected: waiting screen always restores correctly on disconnect and never gets visually corrupted.

## Cache correctness

- Play a new album once, wait for transfer success.
- Replay same track/album and verify cache hit behavior on display.
- Verify app cache-hit badge/status appears only after board render confirmation (`CACHE_RENDERED` / confirmation-compatible `SUCCESS`).
- Verify there is no false-positive "cache hit" state when the board did not visibly update.
- Run "Clear display cache" in app and verify `CACHE_COUNT` drops.
- Expected: cache misses after clear, cache refills correctly.
- Repeat clear-cache twice in a row and verify both runs are acknowledged (`CACHE_CLEARED`) and reflected in app cache count.
- Confirm firmware also emits `CACHE_CLEAR_MS:<n>` and that the app still refreshes count immediately after ACK.
- On repeated cache-hit playback, verify optional `CACHE_HEALTH:*` telemetry remains parse-safe (does not break count parsing).

## Brightness reliability

- Move brightness slider across low/mid/high values (e.g. 20, 128, 255) while connected.
- Expected: display backlight visibly changes on each write without reconnecting.
- Disconnect/reconnect display and verify last value is re-applied from app persisted setting.

## Transition + rendering checks

- Test random transitions for at least 10 images.
- Check for tearing/artifacts in diagonal/circular style transitions.
- Expected: transitions complete without frozen rows or stale regions.

## Latency checks

- In foreground, measure song-change-to-display time across 10 skips.
- Expected: median update latency is under ~1 second on stable BLE.
- Test tracks that have no exact 300x300 art but do have other sizes; expected: still displays via fallback + 240x240 conversion.
- Test a very small and a non-square source image; expected: still displays (center-cropped 240x240).
- Disable internet for 10-20 seconds, then restore it.
- Expected: app auto-recovers and updates current song without reopening app.
- Capture cache-check timing separately (cache-hit songs) before/after firmware cache-lookup optimization (`CACHE_HIT_MS`, `CACHE_MISS_MS`, serial lookup timings).

## iOS UI (themes)

Added with the three-theme UI (`feat/themes-ui`). Nothing here has been run yet. Repeat the visual
checks in each theme (Settings > look / Theme: Crayon and Quiet, each in day and night).

- Safe area, Face ID iPhone: the gear and status dots sit below the status bar / Dynamic Island,
  and the footer line ("47 saved" / "47 cached") sits fully above the home indicator.
- Safe area, home-button iPhone (SE) if available: nothing is clipped at the top, the footer has
  a small margin above the bottom edge, and the playback buttons are fully on screen.
- Art does not jump: skip to a song that is *not* cached and watch a fresh send. The cover must
  stay the same size and position from first byte to ACK, and while the error line or the
  "sending 62%" footer appears and disappears.
- Preview matches the keychain: during a fresh send the app keeps the previous cover while the
  strip fills, then crossfades to the new one at the moment the keychain shows it (both change
  together, within about a second). On a cache hit the app's cover changes as the keychain's
  transition finishes. With Reduce Motion on, the app cuts instead of crossfading.
- Strip: after a cache hit it shows a filled dot and a solid line; after a fresh send a hollow
  ring; while sending a growing line; while preparing a dashed line.
- Dynamic Type: Settings > Accessibility > Display & Text Size > Larger Text, largest size. Every
  screen stays usable (main screen scrolls if needed; dot names hide but the dots stay), nothing
  overlaps, buttons still work. Turn on Bold Text and check that Crayon text gets bolder.
- VoiceOver: dots read "Spotify connected" / "Display not connected"; the strip reads "Display"
  plus its state; playback buttons read "Previous track", "Play"/"Pause", "Next track"; the
  "show stats" switch reads as a switch with its on/off value; the theme options read "selected".
- Crayon strokes render without lag: rapid skips and a full fresh send with the main screen open
  stay smooth, with no visible stutter while the progress strip fills.
- Theme switching: changing the theme in Settings updates the open sheet and the main screen
  immediately, Quiet turns the status bar light, and the choice survives an app relaunch.
- Failed send recovers: start a fresh (uncached) send, then switch the board off or walk out of
  range mid-transfer. Once the app shows the error, the strip must not stay dashed. With the board
  switched off the app shows the new song's cover; after a send rejected with `ERROR:` (board
  still connected) both the app and the keychain keep the previous cover until the retry lands.
- Skip right after a cache hit: play a cached song, then skip at once to an uncached one. The
  preview must end on the new song's cover, never flip back to the cached song's cover.
- Settings, Transitions and Photo open as full-height sheets with no grabber and close by swiping down.
  Stats are no longer a sheet (see the section below).
- Client ID field: tapping it must not offer saved passwords above the keyboard.

## Status LED (WS2812B, GPIO15) — branch feat/status-led
- Boot: the LED is dark through the greeting and the waiting screen (no stray colour at power-up).
- Cached song: brief solid blue during the lookup and cache-hit draw, then a green flash that fades
  out in about 0.7 s.
- Uncached song: blue blink at the miss, dark while the phone downloads, then an orange pulse that
  gets brighter as the frame arrives; green flash once the cover is drawn.
- Prefetch of the next queued cover: the LED stays dark (nothing on screen changes).
- Skip during an orange pulse: the orange stops (dark or blue), and the new song gets its own colours.
- Disconnect mid-transfer: the LED goes dark.
- Brightness: comfortable through the case, not blinding. If too dim or bright, change
  `STATUS_LED_MAX` (26 of 255) in `src/main.cpp`.
- A red double blink means the board rejected data (`ERROR:*`). Note when it happens: a red blink right
  after a skip is the known stale-chunk race, not an LED bug.

## Transition picker, live mirror, stats pages, photo upload — branch feat/transition-picker-stats-upload (BLE 1.12)
Needs the new firmware flashed AND the new app build. Serial monitor on (`pio device monitor -b 921600`).
- Connect: Live tab terminal shows `rx CAPS:transitions` then `tx transition mask: 49 of 49 on`. With
  old firmware instead, Settings > Transitions shows the "older than 1.12" note and Photo refuses.
- Picker: Settings > Transitions lists 49 rows, each with a looping A/B example. "Quick only", "All off"
  and "All on" work; "All off" shows the "display will use all of them" note.
- Toggle test: switch everything off except ONE transition. Skip through 6+ songs (cached and new): the
  board must use only that effect every time (serial `Using transition: ...`), and the Live tab shows the
  same name. Then switch a different one on and confirm it joins the rotation.
- App vs board: on a cached song and on a new song, the in-app cover must play the same-named effect the
  board just drew (approximate look, same family; slightly later than the board). Reduce Motion = cut.
- Fresh draws announce: serial/Live tab show `TRANSITION:<name>` after a NEW (uncached) song too.
- Stats on the main screen: with "Detailed stats" on, tabs Now Playing | General | Live appear under the
  header; tap and swipe left/right switch them; vertical scroll still works; there is no Stats popup.
  General = last transfer, phases, averages, recent records (now with `tr <name>`). Live = last
  transition card, live status lines, scrolling terminal with tx/rx lines and transitions highlighted.
- Photo: tap the small photo icon in the header corner, pick a library photo: it is centre-cropped square
  and sent straight away (no sheet). The board draws it with a transition, serial shows NO `save` for it and the SD count does not rise. Spotify covers stay paused
  (banner "Photo on display"); "Back to Spotify" redraws the current song. Disconnect/reconnect clears the
  hold. Try a portrait, a landscape and a screenshot.
- Regression: rapid skips, disconnect mid-transfer, and a cache-hit-then-skip must behave as before.

## 2026-11-22 session — branch feat/faster-transfer, build #62 (BLE 1.15-1.18)

Check "app build 62" at the bottom of Settings first. Keep `pio device monitor -b 921600` open.

- [ ] Transitions: with every transition on, a run of skips gives a different one each time (serial
      `Transition pick: <name> (<index>) from <n> left`), new ones included (Honeycomb, Gallery, Doors...).
- [ ] Mirrored effects (Push Right, Block Rise, Cube Down) show the picture the right way round.
- [ ] Ripple is smooth (no tearing).
- [ ] Speeds vary 0.4x-1.3x on cache hits; a new song logs `Transition speed: 1.30x`.
- [ ] Album <-> photo: the app card flips and the keychain plays Card Flip both ways; the card behind always
      shows the other picture; after the first show, album -> photo is a cache hit (~1 s).
- [ ] Lighting (still being designed, see PROJECT_STATUS): played song = blue; saved-ahead new song = orange,
      blue flash at draw start, orange; new not on card = orange; app line matches at the same moments.
- [ ] Pop-ups (normal mode only) appear when the keychain turns green: "cache" / "cache"+"new" / "new";
      none for photos; going back to a song just played says "cache".
- [ ] Disconnect (phone Bluetooth off): the keychain shows the white "Bluetooth connected?" screen, never the
      text over the old cover. Repeat a few times.
- [ ] Nerd mode: live details right under the small cover row and its line (owner still reports it wrong).


## GIFs — branch feat/gif (BLE 1.25)

Flash this branch's firmware, install the matching cloud build, keep `pio device monitor -b 921600` open.
Paste your GIPHY key on the Photos page's GIFs tab (or Settings > Advanced) first.

- [ ] Boot log says `Animation buffers: ok`. (MISSING = no PSRAM to spare: GIFs stay off and the app says
      the firmware is too old.)
- [ ] GIFs tab opens on Trending; a search shows Results; ✕ goes back to Trending without a new GIPHY call
      (serial/app log quiet); "More" adds a page.
- [ ] Switching Photos <-> GIFs or reopening the page does not reload (no new results flash in).
- [ ] Tap a GIF: loading light while it sends (~5-10 s), then a transition and the GIF loops on the keychain
      at a normal pace, no tearing, right colours, stretched to the square (nothing cropped).
- [ ] The app's cover plays the same GIF, sharp pixels, same pace; the keychain and the cover stay in step.
- [ ] Tap the cover: back to the song on both; the cover stops animating.
- [ ] Tap one GIF, then quickly another: the second one ends up on the keychain. Tap a GIF, then pick a photo
      before it arrives: the photo wins.
- [ ] Make a GIF from a portrait and a landscape video: the slider moves the start (still updates), the bar
      fills, both come out the right way up, stretched.
- [ ] Close the Photos page mid-conversion: nothing appears on the keychain afterwards.
- [ ] Skip songs during a GIF send, disconnect mid-GIF, power-cycle: no half pictures; after reconnecting the
      song's cover is back (the GIF is gone, as designed).
- [ ] Covers and photos still send and cache-hit as before (the chunk/ACK code is now shared with GIFs).
- [ ] Reduce Motion on: grid thumbnails and the cover show stills.

### GIFs round 2 — feat/gif (BLE 1.26)

- [ ] Clear the card cache from Settings: serial shows `Cache clear complete: removed=<n> failed=0`, the
      count drops to 0, and the files are really gone (card in the computer: `/cache` is empty).
- [ ] GIPHY: tapping a thumbnail now closes the page and sends it.
- [ ] While a GIF sends, the cover shows "GIFs take a little longer to send"; it goes when the GIF is up.
- [ ] Flip: GIF up -> tap cover -> song; tap again -> the GIF comes back in about a second (serial
      `GIF replay — held, showing it`) and plays on the cover too. The card behind shows the GIF's first frame.
- [ ] Power-cycle the keychain, reconnect, tap the cover: the GIF is sent again (replay says not held).
- [ ] Show a photo, then tap twice: the photo comes back (not the GIF). Show a GIF again: the GIF comes back.
- [ ] GIF colours: smooth gradients with a fine still pattern, no crawling noise between frames.
- [ ] Settings: Consumer / Developer lights are under Advanced now; the colour pickers still show in the
      everyday section for Consumer.
- [ ] Cloud build with the `GIPHY_API_KEY` secret: GIF search works with nothing pasted. Without it the tab
      says GIF search isn't set up (video still works).

### GIFs round 3 — feat/gif (favourites merged in)

- [ ] Photos tab: touch and hold a shown photo -> star it; a small star appears. Settings > Keychain has
      "Start-up picture".
- [ ] GIFs tab: GIFs you show appear in Recent (newest first); touch and hold -> star / remove. Touch and
      hold a GIPHY result -> "Add to favourites" (appears in Recent with a star).
- [ ] Start-up picture on, a starred GIF and a starred photo, nothing playing: power-cycle and reconnect a
      few times -> sometimes the photo, sometimes the GIF, never the same twice in a row. Play a song ->
      its cover takes over.
- [ ] Video: pick one -> iOS's trimmer opens (yellow handles, max 15 s) -> Save -> progress -> it plays.
      A 3 s clip is smooth (12 fps); a 15 s clip is choppier (~5 fps). Cancel / swipe the trimmer away ->
      nothing is sent.
- [ ] While a GIF sends, the cover shows "GIFs take longer: about N s" and N is roughly right.
- [ ] Send a new GIF and watch the app's cover: does it play the keychain's transition? If not, open the
      Live log: a line "mirror  no draw request for this transition" means the app lost track of the draw
      (tell Claude); no such line means the mirror ran.
- [ ] GIF glow: Consumer lights, song light "Album". Play a colourful GIF (e.g. a rainbow one): the LED
      follows the frames' colours smoothly, no flicker; with nothing playing it still follows (not the idle
      rainbow). Serial shows `Animation glow colours: <n>ms` (expect well under 200 ms). Other song light
      modes are unchanged during a GIF.

## BLE 1.38 / 1.39 (2026-12-08): timed words, pairing lock, firmware update

Flash by cable once first (`pio run -t upload`): the flash layout changed.

- [ ] Pairing: the box shows a 6-digit code, the iPhone asks for it, then the cover arrives.
- [ ] Reboot the box and force-quit the app: it reconnects with no code.
- [ ] A second phone (or one that was never paired) cannot connect.
- [ ] Settings > Forget this box, forget it in iPhone Bluetooth settings, Pair a box: a new code appears and works.
- [ ] Locked phone: song changes still reach the box.
- [ ] Update: install an app built after a later firmware change; "Update your box" appears, the bar fills, the box
      restarts and shows "Up to date". Unplugging mid-update leaves the old firmware working.
- [ ] Timed words at Start, End and Both, also with the phone locked.
- [ ] Pairing screen: the code and "TYPE IT ON / YOUR PHONE" are large and fit the panel. With an owner set, a second
      phone connecting does NOT change the screen and is dropped within ~10 s.
- [ ] Update with a GIF loaded: it still completes (the box gives up the GIF memory, restarts after a failure). After a
      failed update (switch the phone's Bluetooth off mid-send) GIFs and the next update still work.
- [ ] Rollback: flash a build that panics at start; after 3 crash resets the box boots the previous firmware by itself.
      Normal power cycles never switch firmware.

## Text page and Library tabs (2026-12-08)
- Type a 4-letter word (e.g. "Test"): it stays on one line at the biggest size, never 3 + 1. Two words stack as large as fits.
- Drag the words past the edge of the preview: they can leave the square (a corner stays reachable). Twist with two fingers: they turn, snapping upright near 0. "Reset" appears and puts them back centred and upright. Show on box sends the turned picture; Recent rows replay it.
- Library: switch Photos / GIFs / QR / Text; the title and tab bar stay still and only the content crossfades (no second slide-in).

## Song details live, Aa sync, camera-roll GIFs (2026-12-09)
- Timed words (Start): the title fades in only after the green light has finished, on cache hits and fresh sends.
- Skip quickly through 10 songs with timed words on: covers arrive at least as fast as before, words still show.
- Aa on / off: the app's cover and the box fade in and out together (app no longer ahead).
- Open Settings > Song details: the words appear on the box and stay. Change place, colours (drag the colour wheel),
  align, dim, fade: the box follows each change without a backlog. Go back: the words go away and do not flash again
  for this song (End still shows if picked).
- Song details "When it shows": Always turns Aa on (Now shows it on); Off / Start / End / Both turn it off.
- Live mode -> Settings: the cover flies smoothly into the card; closing Settings goes back to the main layout. Settings
  -> main: no jump when the cover lands.
- GIFs tab: "From a video or GIF" -> pick a GIF saved in Photos: it plays on the box and appears under Saved on your
  box > GIFs. Same for a GIF picked on the Photos tab. A still photo picked on the GIFs tab says so.
- Aa: the button changes the moment it is tapped. Tap it 5 times fast: the box ends on the button's state, no
  flicker storm. With Fade = Slow, words come in and go out slowly on the box and on the app.
- Settings: title, artist and small previous / play / next beside the box; skipping there changes the song.
- Song details open, skip songs: the preview plays the same transition as the box, words follow.
- Where tiles show the playing cover. Stays for goes down to 1 s. Top / bottom: Dim slider changes the band on the
  box (Solid at 100 %).
- Your own colours: one tap on the rainbow square opens the wheel under the squares; the preview is not dimmed.
  Brightness slider makes dark colours.
- Settings -> Now and Settings -> Live (header Live button): the cover glides without a wobble; Live's log is
  already there when it lands.
- Swipe back: in Settings (first page) and in the Library, drag from the left edge: the page follows the finger and
  Now shows through; let go past half or flick: it closes (Settings: the cover flies home); short drag: springs back.
  Inside a Settings sub-page the edge swipe goes back one page only. Vertical scrolling is not affected. Reduce
  Motion: a swipe just closes it.
- Open Settings from Now and from Live: title, bar and controls fly up into the header next to the logo and the Live
  square while the cover flies into the card; nothing stutters; the header's height does not change. Close it: they
  fly back. The header's small controls skip / pause.
- Aa on, skip songs: the cover draws, the green light runs, then the words fade in (box and app together).
- Aa tap: the words start showing at once (quick start, then they settle).
- Update the box: its screen says "updating", the square flashes orange and the percentage counts up.
- Update speed (1.40): with a box already on 1.40 firmware, an update takes well under a minute (was ~1.5-2 min);
  the box's percentage climbs smoothly. Turn Bluetooth off mid-update: the box keeps its old firmware.
- Settings header: no gap above or below; skip / pause in the middle; thin bar under the whole row.

- Header controls (2026-12-09): play / pause in its filled square like the main screen. Opening Settings or the
  Library, the player's words and controls sink and fade, then the small ones drop in at the top; both pages keep
  the header. Library <-> Settings <-> Live switch directly. Words that stay never show on the phone before the box.
- Words timing (1.41): skip a few songs with Aa on and with timed words; the words fade in on the phone and the box
  at the same moment, never on the phone first. Aa on / off mid-song: both change together.

