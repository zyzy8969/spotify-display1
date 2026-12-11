# BLE protocol (Spotify Display)

**Repository:** `spotify-display1` (root). Keep this file aligned with `src/main.cpp`, `python/spotify_album_sender.py`, and `SpotifyDisplay.swiftpm/Sources/SpotifyDisplay/BLEManager.swift`.

Version: **1.44** (signed box updates; Secure Connections pairing only.)

Changes in 1.44 (2026-12-11; release audit, owner: "Yes, option a").
- **Signed firmware updates.** The board says **`CAPS:fwsig`** (after `CAPS:fwl2cap`) and from then on installs only
  signed updates. The begin on the box characteristic (op `0x01`) grows from 21 to **89 bytes**:
  `[0x01][size u32 LE][MD5 16][build u32 LE][r 32][s 32]`. `build` is the update's build number (`FW_BUILD`, commit
  time of the last firmware change) and `r || s` an ECDSA P-256 signature over SHA-256 of the 44-byte manifest
  `"SDFW" + build u32 LE + size u32 LE + SHA-256(image)`, made with the owner's private key (`tools/fw_sign.py`; CI
  secret `FW_SIGNING_KEY`). The public key is built into the firmware (`src/fw_pubkey.h`).
- The board refuses at the begin: a 21-byte (unsigned) begin → `FW:error:unsigned`; `build` lower than its own →
  `FW:error:old` (same build is allowed: a reinstall). Nothing is allocated or erased then.
- The board hashes the image as it writes it to the spare slot and checks the signature at the commit, **before** the
  boot slot changes; a mismatch → `FW:error:signature`, the update is aborted and the old firmware keeps running.
- The app bundles `firmware.sig` (68 bytes: build u32 LE + r + s) next to `firmware.bin` / `firmware.version`. An app
  with no signature (CI without the key) says it cannot update a box that sent `CAPS:fwsig`. Boxes before 1.44 still
  get the 21-byte begin.
- **Pairing is LE Secure Connections only** (`ble_hs_cfg.sm_sc_only`): legacy pairing is refused. No message change.
- The L2CAP channel accepts only the paired owner's connection. No message change.

Changes in 1.43 (2026-12-10; owner: "do everything", "do the big changes … also").
- **ACK before the SD save.** A fresh cover's `SUCCESS` (image characteristic `0x01` + Message `SUCCESS`) now goes as
  soon as it is drawn; the board saves it to SD right after. Saved-ahead covers (`0xFE`) ACK first too and save from a
  copy in the transition scratch buffer. Safe because chunks of the next transfer land in `rxBuffer` and only `loop()`
  touches `imageBuffer`: a cache check sent right after the ACK is handled once the save is done (so it is a hit).
  The next cover goes on air ~0.4 s sooner; the queue prefetch saves ~0.4 s per cover. `TIMES:new` loses `save`.
- **Firmware update over L2CAP.** After `CAPS:fwfast` the board says **`CAPS:fwl2cap`**: the app may send the update's
  pieces over the L2CAP channel as record kind **`0x03`**, body `[offset u32 LE][bytes]` (at most 4092 bytes). Begin
  and commit stay on ffe7; on commit the board waits up to 5 s for pieces still in the channel. Without the channel the
  app uses the 1.40 GATT path.
- **Flash written while receiving.** On begin the board opens the spare slot (`FW:error:space` now comes here) and
  writes each 4 KB as it arrives; the commit only writes the tail and checks the MD5. Nothing on the wire changes.

Changes in 1.42 (2026-12-10; owner: "Run it", the speed plan that starts with a timed baseline). Additive, telemetry only.
- After every drawn fresh frame (cover or `0xFD` photo; not `0xFE` store-only, not GIFs) the board notifies
  **`TIMES:new air=<ms>,wait=<ms>,dec=<ms>,dith=<ms>,draw=<ms>,save=<ms>,bytes=<n>`** on ffe4, after `TRANSITION:` and
  before `SUCCESS`: on-air time (first to last chunk), last byte to `loop()` picking it up, JPEG decode (or inflate),
  dither, transition, SD save, bytes received.
- After every cache-hit draw: **`TIMES:hit look=<ms>,load=<ms>,draw=<ms>`** (index lookup, SD read, transition), right
  after `CACHE_HIT_MS:`.
- No capability flag: clients already ignore messages they do not know. The app shows the values in Live > a transfer's
  details, so one phone log gives the whole skip-to-picture timeline without the serial cable.

Changes in 1.41 (2026-12-09; owner-approved: "no margin"). Additive.
- With `CAPS:songtext3` the board also says **`CAPS:words`**. Every time it starts to show song words (Aa words, timed
  words, a change of words already up) it notifies **`WORDS`** on ffe4, just before the fade-in. The app fades its own
  copy in on that instead of guessing from DRAWN + 1300 ms, so the phone never shows them first; it falls back to
  1.5 s past the green light if no `WORDS` comes. Timed words' hold counts from that moment on both sides.
- Apps that ignore `WORDS` are unaffected. Boards without `CAPS:words`: the app uses DRAWN + 1300 ms, no margin.

Changes in 1.40 (2026-12-09; owner-approved: "Yes, make it faster"). Additive.
- The box characteristic (ffe7) also has **Write Without Response**, and right after `CAPS:fw:<n>` the board says
  **`CAPS:fwfast`**. With it, the app sends the update's data pieces (0x02) as writes without response, paced by
  CoreBluetooth's write window, with every 64th piece and the last one as a write with response. Begin (0x01),
  commit (0x03) and forget stay writes with response. The board checks each piece's offset as before (a gap marks
  the update bad, the commit then answers `FW:error:incomplete`) and the whole image by MD5.
- Apps without `CAPS:fwfast`, or whose phone still has the old ffe7 properties cached, use the 1.39 path (every
  piece with response). The Python tools do not update firmware: nothing to change there.

Changes in 1.39 (2026-12-08; owner-approved). Hardening (same version, no wire change): an unpaired link is dropped after 10 s (was 60); the pairing code is only drawn while the box has no owner; a failed update frees its staging buffer; three crash resets in a row boot the other firmware slot. **Breaking** for clients that do not pair (the Python tools).
- The board is bonded + MITM + LE Secure Connections, IO "display only". On connect it requests security; a new
  phone must type the 6-digit code shown on the board's screen. The first phone that pairs is the **owner**
  (identity address kept in NVS); any other, and any link paired without the code, is disconnected. A link not
  paired within 60 s is dropped.
- Reading ffe1 and writing ffe2, ffe3, ffe5, ffe6, ffe7 need that authenticated link; L2CAP data (1.30) is
  ignored without it; `HB` is sent only on it.
- New characteristic **ffe7** (write with response). First byte is the op:

  | Op | Bytes | Meaning |
  |---|---|---|
  | 0x01 | size u32 LE, MD5 (16) | start a firmware update; board answers `FW:ready` or `FW:error:memory` on ffe4 |
  | 0x02 | offset u32 LE, data | next piece, in order (at most 507 bytes of data) |
  | 0x03 | - | verify and write; `FW:ok` then restart, or `FW:error:incomplete|space|verify` (old firmware stays) |
  | 0x04 | - | forget the owner: delete every bond and disconnect |

- The stats reply adds **`CAPS:fw:<build>`** (commit time of the last firmware change). The app carries a
  firmware build and offers it when that is newer.
- Flash layout is now two app slots (`default_8MB.csv`): one flash by cable is needed to change over.
- There is no reset on the board itself: a lost owner phone means erasing the board by cable
  (`pio run -t erase`, then upload).


Changes in 1.38 (2026-12-08; owner-approved). Additive, no reply, one new `CAPS:`. 1.36 and 1.37 are unchanged.
- The board says **`CAPS:songtext3`** right after `CAPS:songtext2`. Apps never send the 1.38 write without it.
- Cache characteristic write, magic **`0xCAC4E1F4`** (LE): the 24-byte 1.37 header, then 8 more bytes, then up to
  480 mask bytes from `offset` (assembled like 1.37):

  | Bytes | Field |
  |---|---|
  | 15 | flags: bit0 START, bit1 FADE, bit2 END (replaces the 1.37 meaning of bit0) |
  | 24-25 | `delayMs` u16 LE: START shows the words this long after the tagged cover has finished drawing |
  | 26-27 | `holdMs` u16 LE: how long they stay, counted from the end of the fade-in |
  | 28-31 | `endInMs` u32 LE: END shows them this long after the message arrived |

- 2026-12-09 (behaviour, no wire change): words that stay (1.37) for the cover on screen are shown once the green
  "done" light has finished (held until then), never composed into the cover's transition.
- 2026-12-09 (behaviour, no wire change): a total-0 message's `fadeMs` sets how fast the shown words fade out; top /
  bottom bands may now carry `dim` below 100 (the board always blended by it).
- 2026-12-09 (behaviour, no wire change): a START also waits until the board's green "done" light has finished
  (`LED_DONE`, 1300 ms); the app now asks for `delayMs` 1300. The app may send a timed message right after the cache
  check instead of before it (a START that arrives after its cover was drawn counts `delayMs` from its arrival).
- The board keeps the words until another cover is drawn, a total-0 message, or a 1.37 message (words that stay).
  It may arrive before its cover (the usual case) or after. The same tag and mask again (pause, seek, new setting)
  keeps the start already scheduled or done and replaces the end time.
- The app sends END only while the song is playing, timed so the words are gone as the song ends, and sends the
  message again after a pause or seek. App: Settings > Song details; Aa (words that stay) still uses 1.37.


Changes in 1.37 (2026-12-06; owner-approved). Additive, no reply, one new `CAPS:`. 1.36 keeps working unchanged.
- The board says **`CAPS:songtext2`** (right after `CAPS:songtext`, only if its PSRAM buffers allocated). Apps never
  send the 1.37 write to a board that did not say it; they use the 1.36 band messages instead. Python tools ignore it.
- Cache characteristic write, magic **`0xCAC4E1F3`** (LE), 24-byte header then up to 480 mask bytes from `offset`:

  | Bytes | Field |
  |---|---|
  | 0-3 | magic `0xCAC4E1F3` |
  | 4-7 | tag: first 4 bytes of the cover's cache key |
  | 8-9 | offset u16 LE |
  | 10-11 | total u16 LE = 30 x rows (max 7200); 0 = take the shown words away and drop the held ones |
  | 12 | rows (1-240) |
  | 13 | place: 0 bottom band, 1 top band, 2 middle band (vertically centred), 3 whole screen (rows must be 240) |
  | 14 | dim 0-100: percent the art under the band / screen is pulled toward bg (100 = solid band) |
  | 15 | flags: bit0 HOLD, bit1 FADE |
  | 16-17 | fadeMs u16 LE (app sends ~350; 0 = instant) |
  | 18-20 | bg R, G, B (8-bit) |
  | 21-23 | fg R, G, B (8-bit) |

- Mask: 240 wide, 30 bytes a row, MSB = leftmost pixel, 1 = word pixel, `rows` rows. Pieces go in order, with response,
  assembled like 1.36. A header with a bad total / rows / place is ignored.
- Composed pixel = word pixel ? fg : (inside the band / screen rows ? art pulled dim% toward bg : art). Panel only:
  never written into the picture buffer or the SD copy.
- HOLD: if the tagged cover is not on screen yet, the board keeps this one message in a single PSRAM slot and shows it
  as soon as a cover with that tag has been drawn (transfer or cache hit). A held message whose tag does not match
  the next cover drawn is dropped. Without HOLD, a message for a cover that is not on screen is ignored (as in 1.36).
  A new picture, GIF or board screen drops the shown words but not a held slot.
- FADE: the board draws up to 10 frames within `fadeMs`, lerping art -> composed (in), composed -> art (out, using the
  `fadeMs` of the message that put the words up); replacing shown words fades old -> new. No FADE = instant.
- Total 0 removes the shown words (fading out if they were shown with FADE) and clears the held slot.
- App side only (no wire change): Settings "Song name for 5 s only" sends the total-0 message after 5 s.

Revision (2026-12-06, no wire change), 1.37 board behaviour:
- HOLD words are part of the cover's own transition: when a held message's tag matches the cover being drawn (fresh
  transfer or cache hit), the board composes cover + words into a spare buffer and the cover's transition ends on that
  picture, so the words arrive with the cover (no separate fade-in). The SD copy and the board's clean artwork buffer
  never contain the words. A later total-0 or replacing message still fades from the clean artwork.
- Fades are eased: time-based smoothstep (ease-in-out), about `fadeMs`/35 frames (8..40), only the affected rows drawn.
  Typical `fadeMs` from the app: 500 / 1000 / 1500 (Fast / Normal / Slow, default 1000). The old "up to 10 frames" text
  above no longer applies.

Changes in 1.36 (2026-12-06; owner-approved). Additive, no reply, one new `CAPS:`.
- The board says **`CAPS:songtext`** in the stats reply when it can draw the song's title and artist over the cover.
- Cache characteristic write, magic **`0xCAC4E1F2`** (LE), variable length: `magic (4) + tag (4) + offset u16 LE +
  total u16 LE + style (1) + position (1) + rows (1) + 0 (1)` = 16 bytes, then up to 480 bytes of mask from `offset`.
  The mask is a full-width band, 240 x `rows` (1-120), 30 bytes a row, most significant bit = leftmost pixel, 1 = a
  word pixel; `total` = 30 x rows. The app sends pieces in order, with response. `total` 0 = take the band away.
- `tag` = the first 4 bytes of the cover's 16-byte cache key. The board paints the band only if that cover (a song,
  not a photo or GIF) is the one on its screen, so a late write never lands on the next song.
- Style: 0 = black band, white words (board night); 1 = white band, black words (day); 2 = no band, white words with a
  2 px black edge on the art, dimmed to 3/4 under them. Position: 0 = bottom, 1 = top.
- The board paints it on the panel only (never into the picture buffer or the SD copy). Any new picture (cover,
  photo, GIF, board screen) drops it; the app sends it again after each song cover is confirmed (`SUCCESS` /
  `CACHE_RENDERED`), when switched on or off, and when the board's day / night changes.
- The app lays the words out (title bold, artist 0.7x, as large as fits with at most 96 rows, line breaks between
  words only, so any script the phone can draw works). Older boards never say the CAPS, so the app never sends it;
  the Python tools ignore it.

Changes in 1.35 (2026-12-06; owner-approved). Additive, one new message, no reply, no new `CAPS:`.
- Message (notify) **`ANIM_LOOP:<ms>`**: the board's GIF just showed frame 0. Sent when a GIF starts (new,
  from SD or replayed from memory; `<ms>` = 0) and each time it loops (`<ms>` = how long that loop really took,
  which is longer than the GIF's own timing when the board decodes 240 px frames as it plays). The app restarts
  the cover's copy of the GIF at each one and plays it at the measured length, so both stay in step. Not logged.
- **Only while the app is on screen:** the status-light write (ffe6) gains one last byte after the 1.34 rainbow
  speeds, **`app on screen`** (1 = the app is in the foreground, 0 = background). The app sends it with every
  status-light write and writes again when the app comes to or leaves the foreground. The board sends
  `ANIM_LOOP` only while it is 1, from `loop()` only, because a GATT notify wakes a suspended app and a looping
  GIF would wake the phone every few seconds. A disconnect resets it to 0; a pre-1.35 app never sends the byte,
  so it never gets `ANIM_LOOP`.
- Older apps would log it as an unknown message and ignore it; an older board never sends it (the app's copy then
  runs on its own timing, as before). The Python tools ignore it.
- Unrelated to the protocol, same firmware: the board's night screens draw the mono line white (was #8C897F),
  and a new song colour glides in instead of restarting the light. The LED's confirmation / connected green is
  pure green `#00FF00` (was Spotify green `#1DB954`, which read teal); the app's mirror matches.

Version 1.34 (song light "fade", no loading light, rainbow speeds.)

Changes in 1.34 (2026-12-06; owner-approved). Additive, no reply, no new `CAPS:`.
- Status-light write (ffe6): `song mode` (byte 6) gains **`4` = fade**: while a song is on the board the light fades
  from each chosen colour to the next, 3 s per colour, looping (one colour = that colour; none = the static song
  colour in bytes 7-9).
- The colours follow the 1.24 gradient block: `[... gradient count, gradient RGB x count, song fade count, song fade
  RGB x count]` (then the rainbow speeds below). Song fade count = 0-6 (more is read as 6). Like every other colour from the app's
  wheel they are gamma-decoded for the LED before they are sent.
- Changing the colours while fade is chosen shows them at once if nothing else is lit, like a new song colour.
- A 1.23-1.33 board reads mode 4 as off and ignores the extra bytes.
- `colour` (byte 3) gains **`14` = none**: no loading pulse. While a cover loads the song light stays on (if it is
  on), otherwise the LED stays dark; the green "done" still plays. A pre-1.34 board shows 14 as blue.
- **Rainbow speeds**, 2 bytes after the song fade colours: loading rainbow turn in 100 ms steps, song rainbow turn
  in 1 s steps; `0` = the default (0.8 s and 8 s). The app sends Slow / Normal / Fast = 16 / 8 / 4 for loading
  (1.6 / 0.8 / 0.4 s) and 16 / 8 / 4 for the song (16 / 8 / 4 s). So the full write is
  `[... song fade count, song fade RGB x count, loading rainbow, song rainbow]`, up to 52 bytes.
- Firmware look only (no wire change): the 1.24 loading gradient now eases into and out of each colour
  (smoothstep) instead of a straight blend; it is the same code as the song fade.
- Python tools: not implemented (they never write ffe6's song light).

Version 1.33 (day / night for the board's own screens.)

Changes in 1.33 (2026-12-04; "the box" redesign: black and white board screens, a day / night setting).
Additive, no reply.
- **Screen theme write**, Cache characteristic (`0000ffe2-...`), 20 bytes: magic **`0xCAC4E1F1`** (u32 LE, bytes
  `F1 E1 C4 CA`) + theme (u8: `0x00` = night, `0x01` = day) + 15 bytes padding (zeros). Other theme values are ignored.
  Example, day: `F1 E1 C4 CA 01 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00`.
- Night: background `#0E0E0C`, white text. Day: background `#FFFFFF`, text `#111111`. Only the board's own
  screens (boot, "open the app", "play something", "no memory card") change; covers and GIFs never do.
  Firmware look only (no wire change): since 2026-12-05 the screens follow the Figma frames, in the app's fonts
  (Space Grotesk Bold, Geist Mono, from `src/box_fonts.h`, made by `tools/gen_box_fonts.py`), with grey mono lines
  (`#8C897F` night, `#6B6B6B` day) "BLUETOOTH · SEARCHING", "CONNECTED · ON SPOTIFY", "INSERT CARD · RESTART". The
  logo's small inner square (low right, as in the app) is blue `#0A84FF` while searching (flashing with the status
  LED) and green `#3DDC84` when connected (the status LED's green is `#00FF00` since 1.35's firmware; was `#1DB954`); at power-on the logo and
  "the box" sweep one slow rainbow (3 s) in step with the status LED.
- The board keeps the theme in NVS (survives power-off), default night, and redraws the board screen at once if
  one is up (never over a cover or a GIF).
- **`CAPS:daynight`** on Message, in the stats reply right after `CAPS:l2cap:<psm>`: send the write only after it.
  Firmware before 1.33 logs `ERROR: Bad magic 0xCAC4E1F1` and ignores it. The Python sender does not send it.

Version 1.32 (the phone sets the board's clock, so SD files have real dates.)

Changes in 1.32 (2026-12-04; owner: "the sd card its date is 1980 can we fix it so it reflects atcual time").
Additive, no reply, no CAPS.
- **Clock write**, Cache characteristic, 20 bytes: magic **`0xCAC4E1F0`** (u32 LE) + Unix seconds (u32 LE) +
  UTC offset in seconds, east positive (i32 LE; New York in winter = -18000) + 8 bytes padding. The board sets
  its clock and time zone from it (FAT stores local time); every file and folder it writes on the SD card after
  that has the real date. Times before 2023 or offsets of 16 h or more are ignored.
- The board has no clock of its own: its time starts at 0 (1980 on the card) on every boot until this arrives.
- iOS sends it on every connect, right after READY (before the first cover is saved), to any board: firmware
  before 1.32 logs `ERROR: Bad magic 0xCAC4E1F0` and ignores it. The Python sender does not send it.

Version 1.31 (full-size 240x240 GIFs up to 15 s.)

Changes in 1.31 (2026-12-04; owner: "lets make gifs 240 x 240 and longer time avaibale", chose up to 15 s).
Additive.
- **`CAPS:anim240`** in the stats reply (after `CAPS:animcache`): the board takes "ANIM" headers with side 240
  and format 0x02 / 0x03 (JPEG, JPEG delta) of up to **192 frames** and up to **4,718,592 packed bytes**
  (ANIM_MAX_PACKED, 4.5 MiB). The header's raw size stays `count * 2 + count * 240 * 240 * 2` (no longer
  capped at 2 MiB for these). The board keeps only the JPEGs and decodes each frame as it plays, in order,
  one frame ahead; a frame that changes everywhere takes ~90 ms, so busy GIFs may play under the app's 15 fps.
- 120 px GIFs and deflate GIFs keep the 1.25-1.28 limits (2 MiB decoded). A side-240 deflate GIF is still
  limited to 2 MiB raw (about 17 frames). ANIM_MAX_FRAMES is 192 for every format.
- iOS: new GIFs are 240x240 (GIPHY and video), up to 192 frames (videos at 15 fps: 12.8 s, a 15 s clip at
  ~12.8 fps), frame JPEGs at quality 0.80.
  They are sent only to a board that said `CAPS:anim240` (else an error asks for the new firmware). GIFs saved
  before stay 120 px and go as before. Saved 240 px video GIFs keep only their delta JPEGs on the phone.
- Covers' JPEG quality is now 0.95 (was 0.88; app only, the board reads any baseline JPEG).


Changes in 1.30 (2026-12-04; owner: "i want to do l2cap", then "Start Phase 2"; plan in `docs/L2CAP_PLAN.md`).
Additive: GATT image writes work exactly as before and stay the fallback.
- The board's Bluetooth stack is NimBLE-Arduino 2.6.0 (since this branch; Bluedroid has no L2CAP channels).
  The GATT table, UUIDs, advert and messages did not change.
- **`CAPS:l2cap:<psm>`** in the stats reply (after `CAPS:rxcredit`), PSM in decimal (the board uses 129 =
  0x0081). The board accepts one LE credit-based L2CAP channel on that PSM, SDU up to 5000 bytes.
- **Records.** On the channel the client sends exactly what it would write to the Image characteristic, as
  records `[kind u8][len u16 LE][len bytes]`; `len` is 1..4096.
  - `0x01` = a header (the 4/5/10-byte image header or the 16-byte "ANIM" header). Mid-transfer it resyncs,
    as on GATT; an invalid header record is rejected (`ERROR: Invalid image header` + Image 0x02).
  - `0x02` = payload bytes. With no transfer open (a cache check reset it while the bytes were still on their
    way) the board drops them silently.
  - The board reassembles records across SDUs. A record with another kind, `len` 0 or over 4096 means the
    framing is lost: the board notifies **`L2CAP:error`** and ignores the channel until it is reopened.
- Clients send whole records only: on a skip, finish the record on its way, then stop (a cache check or the
  next header follows as usual). The channel is one ordered stream, so an old transfer's bytes always arrive
  before the next header.
- Everything else stays on GATT: cache checks, settings writes, and every reply (`RX:`, heartbeat, ACK 0x01 /
  0x02, `CACHE_RENDERED`, …). **Data on the channel does not wake a suspended iOS app; GATT notifies do**, so a
  backgrounded client refills the channel on each `RX:` / `HB`.
- iOS: opens the channel after the first `CAPS:l2cap` of each connection (iOS does not restore channels), sends
  covers, photos and GIFs over it while it is open, and on `L2CAP:error`, a channel error or a failed open uses
  GATT for the rest of the connection (a transfer cut off mid-way is sent again over GATT). The Python sender
  stays on GATT.


Changes in 1.29 (2026-12-04; owner: "how can we speed up new songs even more", chose "board wakes the app").
Additive.
- **`CAPS:rxcredit`** in the stats reply (after the 1.28 CAPS): during any Image-characteristic transfer (cover,
  photo, GIF) the board notifies **`RX:<payload bytes received>`** on Message each time another 2048 bytes
  have arrived (sent from `loop()`, decimal, counted from the first payload chunk; the header isn't counted).
  No `RX:` for the last partial step; the ACK follows as before.
- Why: iOS freezes a backgrounded app between Bluetooth events, and writes without response produce none, so
  the app used one write with response per round (~2 connection events per 290 B, ~8 KB/s; 43-49 KB/s with
  the app open, owner's serial log). A notify wakes the app, which then refills iOS's write-without-response
  queue. The app keeps the write-with-response round only when fewer than 2048 bytes are still unreported
  (end of payload) or iOS takes no write.
- Step 2048: build 128 tried 1024 and was slower with the app closed (8-14 KB/s against build 127's 12-16,
  owner's screenshots and serial log, 2026-12-04), so 2048 it stays.
- Clients that ignore `RX:` and boards without `CAPS:rxcredit` behave as in 1.28. The Python sender ignores it.

Version 1.28 (GIFs send only what changed between frames, and the board can keep GIFs made from your
videos on its SD card.)

Changes in 1.28 (2026-12-03; owner: "for gifs we should only send what changed between frames ... lets add
caching gifs"). Additive; both announced in the stats reply right after `CAPS:animjpeg`.
- **Delta GIFs** (`CAPS:animdelta`): the 16-byte "ANIM" header may carry format **`0x03`**. Side, count and
  raw size as in 1.27; packed size = the body's size. Body: `count x u16 LE` delay ms, then per frame an
  8-byte record `x, y, w, h` (u8 each, frame pixels) + `u32 LE` JPEG length, then the JPEGs back to back.
  Frame 0 must be whole (`0, 0, side, side`). A frame is the frame before it with its rectangle replaced by
  its JPEG (a baseline `w x h` JPEG, quality 0.88), Bayer-dithered in place with `tx_dither_bayer_rect`
  (the pattern follows frame coordinates, so patches line up). `w = 0` (and length 0) = unchanged. The
  app sends a rectangle (whole 8 x 8 blocks) around every block that differs from what it last sent by
  more than ~4 levels on average or 48 on one pixel; when that box covers 70 % of the frame or more it
  sends the frame whole. A bad table gets `ERROR: Animation JPEG failed` (the app then sends GIFs deflated
  for the connection); a patch that won't decode just leaves the frame before it. The board decodes frames
  in order as they play, as in 1.27. The app's cover is built the same way (same patches, same dither).
- **SD GIF cache** (`CAPS:animcache`): Cache characteristic, 20 bytes: magic **`0xCAC4E1EF`** + 16-byte key
  (the app's MD5 of the header's format byte followed by the transfer body). The board shows the GIF from
  memory (when the one it holds came with that key) or from `/gif/<key hex>.anm` on its SD card, then
  replies `0x01` (after the transition, with `TRANSITION:<name>`); otherwise it replies `0x00`, and the
  next "ANIM" transfer that starts within 5 s is saved under that key once it has played (8 KB at a time
  between frames; file = the 16-byte header, the body, CRC32 of the body). Any cover cache check or 1.26
  replay in between cancels that. A damaged file is removed and counts as a miss. At most 64 files; when
  full the board drops whichever its card lists first. The clear-cache command (`0xCAC4E1EA`) empties
  `/gif` too. GIF files are not in `CACHE_COUNT`.
- **What is cached**: the app asks only for GIFs made from the owner's own videos. GIPHY GIFs are never
  stored on the board (GIPHY's terms: no stored copies), as before: they use 1.26 replay from memory only.
  This reverses "GIFs are never on SD" for video GIFs only.
- Old firmware never says either CAPS, so the app keeps sending format `0x02` / `0x01` and uses replay.
- **Link speed** (same day, owner: background sends are slower): the heartbeat `HB` is every 450 ms (was
  1 s), the app's background poll runs on every one at least 0.4 s apart, so new songs are noticed off the
  app as soon as in it. The board asks for a 15 ms connection interval at connect (was 7.5-15 ms, which iOS
  refused, leaving the link at ~30 ms until the fallback). New Message **`LINK:`** (see the table) reports
  the agreed PHY, packet length, interval and MTU; the board logs the same as `BLE link: …`. The app's
  transfer log shows KB/s for each send and `bg` for sends made with the app in the background.

Changes in 1.27 (JPEG covers and GIF frames: the phone sends JPEGs, the board decodes and dithers them.)

Changes in 1.27 (2026-12-03; owner-approved: "phone send board decod and dither"). Additive: a new format
byte in the 1.11 **10-byte image header**, `0x02` = **JPEG**, announced by `CAPS:jpeg` in the stats reply
(right after `CAPS:deflate`, only when the board could allocate the decode buffers).
- **Header**: `transitionIndex (1)` + `0x02` + raw size `uint32` LE (`115200`, the decoded frame) + JPEG
  size `uint32` LE (1 … 115,200). Every transition byte works as before (`0xFE` store-only, `0xFD` photo).
- **Body**: a **baseline** 240x240 JPEG (the S3 ROM's TJpgDec; progressive files fail). The app sends the
  JPEG at quality 0.88, typically 10-20 KB instead of 115,200 raw bytes (estimate, to measure on the device).
- **Board**: in `loop()`, decodes it to RGB888, then **Atkinson-dithers** it to RGB565 with
  `tx_dither_atkinson` from the shared transition core, then carries on exactly as for a raw frame
  (transition draw, SD save of the dithered frame, ACK). Cache hits are unchanged: the SD copy is the
  finished frame. This **reverses** the old rule that the board never dithers, for JPEG frames only; raw
  and DEFLATE frames still arrive dithered by the phone.
- **App mirror**: the app decodes its own JPEG and runs the same `tx_dither_atkinson`, so its cover matches
  the panel. Apple's and TJpgDec's decoders may differ by a level here and there (chroma upsampling), so the
  two are very close, not guaranteed byte-identical.
- **Failure**: a JPEG the board cannot decode is rejected with `ERROR: JPEG decode failed` (Image `0x02`,
  nothing drawn or saved). The app then sends covers deflated (1.11) for the rest of the connection.
- Old firmware never says `CAPS:jpeg`, so the app keeps sending deflate / raw to it. The Python sender is
  unaffected (it never sends 10-byte headers with `0x02`).
- **GIFs** (same day, owner: "make sure the same jpeg is being used for gifs"): the 1.25 16-byte "ANIM"
  header may carry format **`0x02`**, announced by **`CAPS:animjpeg`** (right after `CAPS:replay`, only when
  the decode buffers exist). Side, count and raw size mean what they did (raw = the decoded layout:
  `count x u16` delays + `count x side x side x 2`); packed size is the body's size. Body: `count x u16 LE`
  delay ms, then `count x u32 LE` JPEG lengths, then the JPEGs back to back (each a baseline `side x side`
  JPEG, quality 0.88). The board decodes each and dithers it with **`tx_dither_bayer`** (shared core, the
  same 8x8 thresholds as before; GIFs keep Bayer because error diffusion shimmers from frame to frame) into
  the same buffer layout a 1.25 inflate gives, so looping, replay (1.26, its key uses this packed size) and
  the LED glow are unchanged. A bad body gets `ERROR: Animation JPEG failed`; the app then sends GIFs
  deflated for the rest of the connection. The app builds its cover animation from the same JPEGs with the
  same function. Video GIFs saved on the phone keep their JPEGs (`<id>.jpgs`); ones saved before 1.27 go
  deflated.
- Firmware, no wire change (later the same day): a JPEG GIF is no longer decoded whole before it shows.
  The board checks the length table, decodes frame 0, draws it and ACKs; every other frame is decoded the
  first time it is due (or ahead, while the board waits for the next frame). The JPEGs stay in the
  animation buffer, so replay (1.26) still works until a new GIF starts arriving over them.
- Firmware, no wire change: with the 1.23 song light on "album colour" (mode 3), the board works the colour
  out itself from the cover it just drew (same method as the app's `AlbumLightColour`), before the green
  pulse, and uses that instead of the app's. The app's colour arrived only after it had the picture, so
  the previous song's colour used to show first. The app still sends it (older firmware needs it); a new
  album colour from the app no longer restarts the fade-in.
- Firmware, no wire change: when an image or GIF transfer starts on a link slower than 15 ms, the board
  asks for 15 ms again (at most every 5 s). The 7.5-15 ms / 15 ms requests used to go out only around
  connecting, so a link iOS slowed later (app in the background) stayed slow.

Version 1.26: GIF replay: the board shows the GIF it still holds again, for the cover <-> GIF flip.

Changes in 1.26 (2026-11-24; owner-approved). Additive: **GIF replay**, announced by `CAPS:replay` (after
`CAPS:anim`). Cache characteristic write, 20 bytes LE: magic `0xCAC4E1EE` + frame count `u16` + raw size
`u32` + packed size `u32` + 6 padding bytes, i.e. the identity of the last GIF the app sent. The board keeps
its last good GIF in PSRAM after a cover or photo replaces it on screen (until a new GIF arrives or the board
powers off; never on SD). If that identity matches, it draws frame 0 with a random enabled transition (or the
1.16 one-shot), loops it as in 1.25 and sends `TRANSITION_START` → `DRAWN` → `TRANSITION:<name>` → Cache
`0x01`. Otherwise it replies Cache `0x00` at once and the app sends the GIF again (1.25 transfer). Like a
cache check it waits for a finished transfer to be drawn and drops a partial one; it counts as an owed cache
reply. Firmware fix with no wire change: the clear-cache command (`0xCAC4E1EA`) now really deletes
`/cache/*.bin` (and leftover `.tmp`). It deleted by bare file name, which failed for every file, then
emptied the in-memory index anyway, so the app showed 0 while the card kept everything.
App: GIF frames are now ordered-dithered (8x8 Bayer, same thresholds as `DitherMode.bayer`), not rounded.
App, later the same day (no wire change): GIFs may now have up to 72 frames (72 x 28,802 bytes fits the 2 MiB
buffer); videos are trimmed in iOS's own trimmer (up to 15 s) and sampled at up to 12 fps, fewer for a long
clip; the app refuses a GIF whose deflated stream would pass 2 MiB. Shown GIFs go to a Recent list on the
phone (GIPHY ones as links only); starred GIFs can be the start-up picture, sent with the 1.25 transfer.
Firmware, no wire change: while a GIF plays and the 1.23 song light is "album colour" (mode 3), the consumer
LED follows each frame's colour (worked out on the board when the GIF arrives, same method as the app's
`AlbumLightColour`, gamma 2.2), gliding over ~150 ms. It wins over the 1.22 idle rainbow.

Version 1.25: GIFs: one 16-byte "ANIM" header + a deflated stream of every frame; the board loops it.

Changes in 1.25 (2026-11-24; owner-approved). Additive: a new **animation transfer** on the Image
characteristic (ffe3), announced by `CAPS:anim` in the stats reply (sent only when the board could set
aside its two 2 MB PSRAM buffers).
- **Header**, 16 bytes, LE: magic `0x4D494E41` ("ANIM" as bytes) + format `0x01` (raw DEFLATE; the only
  one) + frame side `120` or `240` + frame count `u16` (1-96) + raw size `u32` + packed size `u32`.
  Raw size must equal `count * 2 + count * side * side * 2`, at most 2 MiB; packed size 1..2 MiB.
- **Body**: the packed bytes, chunked like an image. Inflated, they are `count` frame delays (`u16` LE,
  milliseconds; the board clamps to 30-5000) followed by `count` frames of `side x side` RGB565 LE.
  A 120 frame is drawn pixel-doubled to 240x240.
- The board draws frame 0 with a random enabled transition (or the 1.16 one-shot), then sends the usual
  fresh-frame order (`TRANSITION_START` → `DRAWN` → `TRANSITION` → Image `0x01` → `SUCCESS`) and loops
  the frames from `loop()` at their delays. Never written to SD (GIPHY's terms forbid storing copies;
  a power cycle or disconnect ends it). Any non-probe cache check, any drawn image transfer, a new
  animation or a disconnect stops it; probes and store-only prefetches do not.
- Errors: `ERROR: Invalid animation header` (bad header) or `ERROR: Animation decompress failed`, both with
  Image `0x02`. Deliberately not `ERROR: Decompress…`, which makes the app send covers raw.
- A valid animation header mid-transfer is a resync, like an image header. A 1.24 board answers the
  16-byte header with `ERROR: Invalid image header`; the app only sends it after `CAPS:anim`.
- App: GIFs come from GIPHY search (the owner's own API key, Settings or the GIFs tab) or from 4 s of a
  video from a chosen start (12 fps). Nothing is saved on the phone. Frames are 120x120, stretched to the
  square (nothing cropped, like photos), rounded to 565 without dither (Bayer dither since 1.26), at most 48. The app's cover plays
  the same frames while the GIF is up.
  Python tools: not implemented (they never send animations).

Changes in 1.24 (2026-11-24; owner-approved). Additive: the status-light write (ffe6) may carry
`[... 12 bytes of 1.23 ..., gradient count, R, G, B x count]`, up to 31 bytes. Byte 13 = how many gradient
colours follow (0-6; more is read as 6), then that many RGB triples. `colour` (byte 3) gains `13` =
gradient: the loading pulse fades from each colour to the next, 1 s per colour, looping (one colour = that
colour; none = blue). Changing the colours while gradient is chosen previews them like any colour change.
A 1.19-1.23 board shows 13 as blue. No new `CAPS:`. App only (no wire change): Settings shows red, orange,
yellow, green, blue, indigo, violet, pink and white, then Rainbow / Wheel / Gradient; the swatches are sent as the
custom RGB (12), so the old named colours 0-10 are no longer sent (a saved one becomes custom with the
same RGB). The album song colour now takes the colour covering the most of the cover (it was the most
vivid one), keeps the cover's own saturation, and is gamma-decoded (2.2) for the LED's linear PWM, so
it looks like the cover on the screen. Colours picked on the app's colour wheel (static song colour,
custom loading colour, gradient colours; an LED-only wheel: hue and strength at full brightness) are gamma-decoded the same way before they are sent; the nine
swatches go as they are (tuned by eye on the LED).

Changes in 1.23 (2026-11-24; owner-approved). Additive: the status-light write (ffe6) may carry 12 bytes:
`[level, style, colour, preview, nothing playing, song mode, song R, song G, song B, custom R, custom G, custom B]`.
- `song mode` (byte 6): what consumer lights show while a song is on the board and nothing else is lit.
  `0` off (as before), `1` slow rainbow (one colour wheel per 8 s), `2` a static colour, `3` the album's
  colour. Bytes 7-9 are that colour's RGB (modes 2 and 3; the app works the album colour out from each
  cover it sees drawn, `AlbumLightColour`, and re-sends the write when it changes). The loading pulse and
  green confirm still play for every new cover; the song light fades in (0.4 s) after the green. The
  nothing-playing rainbow (1.22) wins over it. A new mode / colour shows at once if nothing else is lit,
  and ends a held loading-colour preview (1.21). Not saved on the board; the app sends it on every connect.
- `colour` (byte 3) gains `12` = custom: the loading pulse uses bytes 10-12 as RGB (the app's colour wheel).
  A 1.19-1.22 board shows 12 as blue.
Developer lights ignore bytes 6-12. Older firmware reads only the bytes it knows, so no new `CAPS:`. The
board has one status LED (a single WS2812B on GPIO15).

Changes in 1.22 (2026-11-23; owner-approved). Additive: the status-light write (ffe6) may carry a 5th byte,
`nothing playing`. `1` = the app is signed in to Spotify and no song is loaded (it shows "Play something on
Spotify"); `0` = a song is loaded (playing or paused). While it is `1` and nothing else is lit, consumer
lights loop a slow rainbow (one colour wheel per 6 s, below the loading pulse and the green / error lights).
Cleared on disconnect; the app sends it with every status-light write, so a reconnect restores it.
Developer lights ignore it. 1.19-1.21 firmware reads only the bytes it knows, so no new `CAPS:`. Also in
this firmware (no wire change): a fresh cover's green pulse is held at full brightness through its SD save
instead of sitting dark, and `STATUS_LED_MAX` is ~59% (was ~47%).

Changes in 1.21 (2026-11-23; owner-approved). Additive: the status-light write (ffe6) may carry a 4th byte,
`preview`. `1` = keep pulsing the loading colour now (the app's colour picker is open; a colour change while
held switches the colour in place); `0` = stop. The hold also ends with the next cache check, a disconnect,
or after 2 minutes. Consumer lights only; ignored while a cover is loading. 1.19-1.20 firmware already
ignores the 4th byte, so no new `CAPS:`. Rainbow loading colour: one turn per 0.8 s.

Changes in 1.20 summary: (more consumer loading colours, and a rainbow one.)

Changes in 1.20 (2026-11-23; owner asked for more colours). Same 3-byte ffe6 write as 1.19, more values
for its `colour` byte: `6` orange, `7` yellow, `8` cyan, `9` lavender, `10` coral, `11` rainbow (the pulse
also turns through every hue, one turn per 0.5 s; 0.8 s since 1.21). When a write changes the colour, a consumer board that
shows nothing else pulses the new colour twice (3.2 s) as a preview. A 1.19 board treats 6-11 as out of range and shows blue;
no new `CAPS:` message. App behaviour (no wire change): the "new" / "cache" pop-up words show only with
developer lights.

Changes in 1.19 summary: (consumer / developer status lights and the loading colour, on the ffe6 write.)

Changes in 1.19 (2026-11-23; owner-approved format). Additive: old firmware never announces `CAPS:lights`,
so the app keeps sending it the 1-byte write; old apps never send 3 bytes, so new firmware keeps its saved
style.
- **Status light write (ffe6) may carry 3 bytes**: `[level, style, colour]`.
  - `level` — as in 1.13 (0..255 of the safety cap, 0 = off).
  - `style` — `0` = consumer lights (default), `1` = developer lights (the per-song blue / orange / green of
    1.17-1.18). Other values = consumer.
  - `colour` — consumer loading colour: `0` blue, `1` purple, `2` white, `3` amber, `4` pink, `5` teal.
    Out of range = blue.
  A 1-byte write still sets only the level. Any other length is ignored (as before). The board saves
  `style` and `colour` in NVS (namespace `lights`), so its power-on light follows the last choice. Send the
  3-byte form only to boards that announced `CAPS:lights`: older firmware drops it, level included.
- **`CAPS:lights`** — sent on every stats request after `CAPS:newsong`.
- Consumer lights (firmware behaviour, no further wire change): one slow rainbow (3 s) at power-on; blue
  flashing (on/off, 1 s, with the waiting screen's squares) whenever no phone is connected, at power-on and after a connection is lost (both light
  styles; was white breathing / an amber blink until 2026-12-04); green (1.6 s: rise, hold, fade) on connect,
  in both styles (was a 1 s rainbow sweep); a pulse (1.6 s) in the loading colour from a cache
  miss reply (or a hit's `TRANSITION_START`) until `DRAWN`; then one short green pulse (0.5 s); three red blinks on an error. Low battery / charging are stubbed (no charge-status pin; the battery
  sense is not read). Nothing flashes faster than ~3 a second: the developer saved-ahead flash and the red
  blinks now use 170 ms halves (were 150 ms).
- App behaviour (no wire change since 1.18): the blue / orange developer flash means "cover saved ahead by
  the app's queue prefetch, not drawn yet"; the 1.17 new-song magic is sent only for those. The board lights
  the LED next to the notify the app mirrors (`TRANSITION_START`, the miss reply, `DRAWN`).

Changes in 1.18 (2026-11-22). Additive: old apps ignore the message; old firmware never sends it (the app
then shows no "new" / "cache" word).
- **`DRAWN`** — Message notify sent the moment a cover is fully drawn, together with the green status LED:
  fresh frames right after the transition (before the SD save and the `SUCCESS` ACK), cache hits after the
  draw. Not sent for store-only (`0xFE`) frames. The app pops its "new" / "cache" word on it, so the word
  appears when the keychain turns green. Photos (`0xFD`) send it too; the app ignores it for them.
- App behaviour (no wire change): photos are no longer sent display-only. The app cache-checks a photo
  under its own key (MD5 of `photo:<md5 of the JPEG>` + dither suffix); a hit draws it from SD, a miss sends
  it with a `0xFF` header so the board saves it. The first show is a transfer, every later album -> photo
  swap is a cache hit. `0xFD` stays valid for other clients.

Changes in 1.17 summary: (new-song cache check: songs the keychain has never shown light the orange LED, even from SD.)

Changes in 1.17 (2026-11-22; owner asked for the orange light on every new song, prefetched ones too).
Additive: the app sends the new magic only to boards that announced `CAPS:newsong`.
- **New-song cache check** — same 20-byte Cache write as a normal check, magic `0xDEADBEE1`, sent for a
  song the app has never seen the keychain show (its own list of played track ids). Identical behaviour and
  reply; only the status LED differs: orange from the start; on a hit (saved ahead) a 250 ms blue flash, then
  orange while the cover draws, then green; on a miss the usual transfer orange. A song played before gets
  the plain check (blue). The app's progress line shows the same colours at the same time (it flashes on
  the hit's `TRANSITION_START`).
- **`CAPS:newsong`** — sent on every stats request after `CAPS:next`.
- Firmware note (no wire change): a new song's transition (fresh song transfer, or a new-song cache check)
  always runs at 1.3x, the top of the random range; the transition itself is still a random pick.
  `TRANSITION_START` reports that speed as usual.

Changes in 1.16 summary: (one-shot transition for the next draw: photo <-> cover swaps flip on the keychain.)

Changes in 1.16 (swap flip, 2026-11-22; owner asked for the keychain to flip like the app's card). Additive:
old firmware never announces `CAPS:next`, so the app never sends it the write; old apps ignore `CAPS:next`.
- **One-shot transition** — Cache characteristic write, 20 bytes: magic `0xCAC4E1ED` (u32 LE) + index (u8) +
  15 bytes padding. The next drawn frame that would otherwise pick at random (cache hit, `0xFF` or `0xFD`
  header) draws this index instead, once; retired or out-of-range indices are ignored. It expires after 15 s
  and on disconnect. No reply. Since 2026-11-23 (later) the app picks every draw's transition itself from the switched-on ones and sends it here right before each draw request (fresh song frames also carry it in the header byte), so the board never picks one the person switched off; the mask stays as the fallback. Before that it only sent Card Flip (23) right before the draw request of a photo <-> cover
  swap (the photo header, or the cache check for the cover coming back).
- **`CAPS:next`** — sent on every stats request after `CAPS:t128`.

Changes in 1.15 summary: (65 more transitions, indices 52-116; enabled-transitions mask widened to 128 bits; speeds for every index.)

Changes in 1.15 (build-46 transitions merged into the shared core, 2026-11-22; owner asked for them).
Additive and backward compatible both ways. This is what the `feat/y2k-transitions` branch (build 46) called
"1.13"; that number was already taken here by `TRANSITION_START`, so the same wire format ships as 1.15.
- **Transition indices 52-116 are valid.** 52-80 are quick threshold-map variants (inverses, mirrors and
  new Box/Plus/Wheel/Random Bars/Halftone maps; core `VARIANTS` table), 81-88 are mirrored versions of frame
  effects (Push Right, Card Stack Left, Cube Turn Reverse, Corner Peel Reverse, Accordion Reverse, Block Rise,
  Melt Up, Jelly Rise), 89-98 are Zoom Out, Infinite Zoom Out, CRT Off, (92 retired), Neon Scan, Glass
  Sweep, Pixelate, VHS Glitch, Cube Up, Cube Down, and 99-116 a slideshow set after PowerPoint 2003/2010 and
  Google Slides: Comb Horizontal, Comb Vertical, Cover Down, Uncover Left, Uncover Down, Fade Through Black,
  Newsflash, Strips, Wedge, Checkerboard Across, Honeycomb, Glitter, Shred, Gallery, Doors, Ripple, Flash,
  Fly Through. Names are `tx_name()` in the shared core. 52-80 and 106-110 count as quick.
  **Retired:** 75-80 (neon edges) and 92 (Matrix Rain): never picked at random, not listed in the app; forced,
  they draw Quick Iris / Rain Columns. All of them run in the shared core, so the app's live mirror plays
  them exactly too.
- **Mask is 128 bits.** Same 20-byte write: magic + mask bits 0-63 (`u64` LE) + bits 64-127 (`u64` LE, the
  former padding). **Bit 127 set** marks a 1.15 mask; without it (a 1.12-1.14 app sends zeros) the board
  treats indices 64+ as enabled. Older firmware ignores the upper half, so a 1.15 app works with it. An
  all-off mask still means "no transition" (1.13).
- **Speeds write may carry 117 slots** (122 bytes: magic + flags + one byte per index 0-116). 1.15 firmware
  also still takes the 57-byte 1.14 write (indices 52+ then run at the default). The app sends 117 slots
  only after `CAPS:t128`.
- **Random speed range is 0.4x-1.3x** (uniform; was 0.5x-2x log-uniform), and the app's per-transition
  slider is 40..130. The app now turns random speed on by default.
- **`CAPS:t128`** — sent on every stats request after `CAPS:speeds`.
- Firmware note (no wire change): the shuffle bag covers all 128 indices and picks with the hardware RNG;
  each pick logs `Transition pick: <name> (<index>) from <n> left in this round` on serial.

Changes in 1.14 (transition speeds, 2026-11-22; owner-approved). Additive: old firmware never announces
`CAPS:speeds`, so the app never sends it the new write; old apps ignore `CAPS:speeds` and the extra field.
The Python sender is unaffected.
- **Transition speeds** — Cache characteristic write, 57 bytes (the only cache write longer than 20):
  magic `0xCAC4E1EC` (u32 LE) + `flags` (u8; bit 0 = random speed) + 52 bytes, one per header transition
  index 0-51: `0` = default, `25`..`250` = that transition always runs at value/100 speed. Default is 1x,
  or, with the random flag, a random speed per draw in 0.5x..2x (log-uniform). The app uses 50..200 and
  sends it on every connect (after `CAPS:speeds`) and when the person changes it. No reply. RAM only.
  How speed works: frame-composed transitions (index >= 18) draw value-scaled fewer/more frames; the older
  drawn ones (0-17) scale their pauses, and when slowing down the board also stretches each step's
  drawing time. The shared core takes it as `tx_set_speed()`.
- **`TRANSITION_START` gains a 5th field** — `TRANSITION_START:<index>:<seed>:<expectedMs>:<oldBlack>:<speedPct>`.
  `speedPct` = the speed this draw uses x100 (e.g. `150`); `expectedMs` is already for that speed. Missing
  (1.13 firmware, or index 255 "none") = 100. Clients render the mirror at that speed.
- **`CAPS:speeds`** — sent on every stats request next to `CAPS:transitions`.

Firmware behaviour notes (2026-11-22, no wire change): fresh (new-song) frames with a `0xFF` header pick from
**every** enabled transition, the same as cache hits (they used to be limited to the quick set, see 1.11 /
1.12 below). Random picks use a shuffle bag: every enabled transition is drawn once before any repeats.

Changes in 1.13 (live transition mirror). Additive: old apps ignore the unknown message; old firmware never
sends it; the Python sender is unaffected.
- **All transitions off** — an enabled-transitions mask with no live bit set now means "no transition": random picks (`0xFF` headers, `0xFD` photos and every cache hit) draw the new frame at once and announce `TRANSITION_START:255:0:0:<oldBlack>`; index 255 = none (clients cut). In 1.12 an empty mask meant "all enabled".
- **Status LED brightness** — new optional characteristic `ffe6` (write, 1 byte). 0..255 scales the
  on-board WS2812B within its fixed safety cap (`STATUS_LED_MAX`, ~59% of full power since 2026-11-23, was ~47%): 255 = the cap
  (default after boot), 0 = LED always off. Not persisted on the board: the app re-sends its saved value
  on every connect, like screen brightness. Clients must treat `ffe6` as optional (older firmware lacks
  it). The service now reserves 30 attribute handles so it fits.
- **Transition start** — Message `TRANSITION_START:<index>:<seed>:<expectedMs>:<oldBlack>`, sent right
  before the board starts drawing a transition (after the 1x1 panel-window resync pixel, before the first
  transition draw). Sent for every drawn frame: cache hits, fresh covers and display-only `0xFD` photos.
  Never for store-only `0xFE` prefetch frames (they are not drawn).
  - `index` — decimal transition index that will actually be drawn: retired slots already resolved to
    their twin, and `0` (Wipe Up) when the board lacks the compose buffers and the pick was a
    frame-composed one (index >= 18).
  - `seed` — decimal `uint32` the board passes to the shared core's `tx_run`; it drives the random
    choices (Random Blocks, Crack Split). Same index + seed + frames = the same pictures.
  - `expectedMs` — that index's measured draw time from its last draw since boot, `0` if not drawn yet.
  - `oldBlack` — `1` if the old frame is all black (nothing was on the panel, so the board blanked its
    copy of the previous cover), else `0`.
    Clarified 2026-12-06 (no format change): with no cover up but the board's own logo or "play something"
    screen showing, the board now uses that screen as the old frame and sends `0`; a client with no frame of
    its own for the panel renders the same screen (iOS `BoxScreenMirror.frame565`). `1` only when no such
    screen is known.
- The transitions themselves now live in a shared C++ core
  (`SpotifyDisplay.swiftpm/Sources/TransitionsCore`), compiled into both the firmware and the iOS app, so
  the app can render the same frames as the board. `TRANSITION:<name>` and every other message are unchanged.


Changes in 1.12 (transition picker + photo upload). Additive: old clients, old firmware and the Python
sender are unaffected.
- **Enabled-transitions mask** — Cache characteristic write, 20 bytes: magic `0xCAC4E1EB` (u32 LE) +
  mask `u64` LE + 8 padding bytes. Bit *i* set = header transition index *i* may be picked at random
  (indices 0-51; retired 5, 10, 16 are ignored). It governs random picks only (`0xFF` headers and every
  cache hit); a forced header index is still honoured. A mask with no live bit set meant "all enabled" in 1.12; since 1.13 it means "none": random picks draw the new frame at once with no transition (announced as `TRANSITION_START:255:0:0:<oldBlack>`). Forced header indices still draw. After power-up every transition is enabled until the app sends a mask.
  The board keeps it in RAM only, so the app sends it on every connect. No reply. Fresh (new-song)
  draws picked from the quick set in 1.12/1.13; since 2026-11-22 they pick from every enabled one.
- **Fresh draws announce their transition** — Message `TRANSITION:<name>` is now also sent after a fresh
  transfer is drawn, before the Image `0x01` ACK / `SUCCESS` (previously cache hits only). The iOS app
  replays that effect on its cover and shows it in the Live tab.
- **Display-only frame** — image header `transitionIndex` `0xFD`: draw the frame with a random enabled
  transition but do **not** save it to SD (photo upload). Same ACK as a normal frame. Needs no cache check
  first; the board ignores `transferCacheKey` for it.
- **Capability** — Message `CAPS:transitions`, sent with the stats reply (next to `CAPS:deflate`). Clients
  must send the `0xFD` header byte only after seeing it on the current connection (old firmware would treat
  `0xFD` as a random frame *and save it*). The mask write is safe before it: old firmware only logs it as a
  bad magic, and no firmware replies to it. The iOS app therefore sends the mask right after `READY`, before
  its first cache check of the connection (so the first cover after a connect or board reboot already obeys
  it), and again once `CAPS:transitions` arrives. Writes on the Cache characteristic are handled in order,
  so the mask is in place before that cache check.
- The Python sender is unchanged (it never sends any of this).

Changes in 1.11 (faster sending). Additive: old clients and the Python sender are unaffected.
How 1.10 worked and how to roll back: `docs/ROLLBACK_FASTER_TRANSFER.md` (tag `backup/pre-faster-transfer`).
- **Compressed frame** — new 10-byte image header: `transitionIndex (1)` + `format (1)` = `0x01`
  (raw DEFLATE, RFC 1951, no zlib header) + raw size `uint32` LE (must be `115200`) + packed size
  `uint32` LE (1..115200). The body is that many bytes of the deflated RGB565 frame. Firmware inflates it
  once complete (ROM `tinfl_decompress`), then draws / saves / ACKs exactly as for a raw frame.
  `0xFE` store-only works the same with compression. If inflating fails or yields anything but 115,200
  bytes, nothing is drawn or saved and firmware sends `ERROR: Decompress failed` + Image `0x02`; the iOS
  app then sends raw frames for the rest of the connection.
- **Capability** — in reply to the stats request (`0xC0FFEEE1`), firmware that can inflate first sends
  Message `CAPS:deflate`, then `CACHE_COUNT` as before. Clients must send the 10-byte header only after
  seeing it on the current connection (old firmware rejects it as `ERROR: Invalid image header`).
- **Link parameters** (no GATT change) — on connect firmware asks for a 7.5–15 ms connection interval and
  251-byte LE data length. If the phone refuses or keeps an interval above 15 ms, firmware asks once for
  15 ms (the shortest Apple-compliant value). Outcomes are logged on serial (`BLE: Connection interval …`,
  `BLE: Data length …`).

Changes in 1.10: header `transitionIndex` values 28-39 are new transitions (Corner Peel, Shatter, Cube Turn,
Jelly Drop, Tile Spin, Infinite Zoom, RGB Split, Accordion, Ink Bleed, Crack Split, Sand Pile, Halftone), and
40-51 are quick ones (Quick Iris, Diamond Iris, Heart Iris, Clock Sweep, Bow Tie, Wind, Polka Dots, Rain
Columns, Wave Wipe, Venetian H, Spiral In, Luma Wipe). With `0xFF`, a fresh transfer picks only from the
quick set; a cache hit picks from all. Valid indices now end at 51; `0xFE` (store-only) and `0xFF` (random) are unaffected. All earlier indices are
unchanged.

Changes in 1.9 (prefetch): the app can put the *next* queued song's cover on the board's SD card ahead
of time, so that song's normal cache check is a hit. Two additions, both opt-in, nothing existing changes:
- **Probe** — Cache characteristic write with magic `0xDEADBEE0` + 16-byte key. Answered with the same
  1-byte Cache notify (`0x01` on SD / `0x00` not on SD) but the board **never loads or draws** and sends
  no `CACHE_HIT_MS` / `TRANSITION` / `CACHE_RENDERED` / `SUCCESS` messages.
- **Store-only transfer** — image header `transitionIndex` `0xFE`: the frame is received and saved to SD
  under the key of the preceding cache check / probe, **never drawn**. ACK is Image notify `0x01` only (no
  Message `SUCCESS`, which the iOS app also reads as a cache-hit render confirmation). Errors as usual.
  A cache check during a store-only frame discards it like any partial frame. `0xFE` is no longer a
  valid forced transition index (it never was a real one: indices end at 27, 51 since 1.10).
The Python sender never sends either and is unaffected.

Changes in 1.8: header `transitionIndex` values 17-27 are new transitions (Checker Cascade, Card Stack,
Static Dissolve, Dither Fade, Push Left, Crossfade, Card Flip, Tile Flip Wave, Block Drop, Melt, Zoom Punch).
Indices 5 (Slide), 10 (Curtain) and 16 (Zigzag) duplicated other transitions and are retired: random
selection skips them, and if forced they draw Wipe Left, Vertical Split and Barn Doors. Other indices are
unchanged. `0xFF` (random) is still what the iOS app sends. `TRANSITION:<name>` messages can carry the new names.

Changes in 1.7.1: documents Message notifies the firmware already sent but this file did not list
(`CACHE_HIT_MS:`, `CACHE_MISS_MS:`, `TRANSITION:`, and the `SUCCESS` that follows a cache hit). See
**Message reference**. Firmware, the iOS app and the Python tools are unchanged.

Changes in 1.7: firmware notifies Message `HB` every ~1 s while connected (see **Heartbeat**). Clients that
log or collect unknown messages must ignore it.

## Peripheral

- **GAP name**: `Spotify Display` (iOS filters on this name when scanning.)
- **MTU**: Firmware requests **517** (512-byte payload typical). Clients should chunk writes using negotiated MTU (`maximumWriteValueLength` on iOS, 512 in Python reference).

## GATT

| Item | UUID |
|------|------|
| Service | `0000ffe0-0000-1000-8000-00805f9b34fb` |
| Status (notify) | `0000ffe1-0000-1000-8000-00805f9b34fb` |
| Cache (write + notify) | `0000ffe2-0000-1000-8000-00805f9b34fb` |
| Image (write + notify) | `0000ffe3-0000-1000-8000-00805f9b34fb` |
| Message (notify, UTF-8) | `0000ffe4-0000-1000-8000-00805f9b34fb` |
| Brightness (write, 1 byte 0..255) | `0000ffe5-0000-1000-8000-00805f9b34fb` |
| Status LED (write: 1 byte level 0..255, 1.13; or 3 bytes level + style + colour, 1.19; + preview, 1.21; + nothing playing, 1.22; + song light + RGB + custom loading RGB, 1.23; + gradient colours, 1.24) | `0000ffe6-0000-1000-8000-00805f9b34fb` |

Subscribe to **Status**, **Cache**, **Image**, and **Message** notifications after discovery. Firmware signals readiness with status byte `0x01` and/or message `READY`.

**Readiness must be read, not only awaited.** Firmware notifies `READY` from its connect callback, which fires before the client has discovered services or enabled notifications, so that notify is normally dropped. The Status characteristic is readable and holds `0x01` while connected (`0x00` after disconnect); clients should **read Status after subscribing**. The iOS app does this.

## Cache check (write to Cache characteristic)

**20 bytes**, little-endian:

1. **Magic** `0xDEADBEEF` (4 bytes) — cache lookup (draws on a hit), or `0xDEADBEE0` — probe (1.9: answers only, never draws).
2. **Key** (16 bytes) — MD5 digest of canonical identifier source (`album:<spotifyAlbumId>` preferred, fallback `url:<imageURL>`). App sends this hint; firmware owns filename/version semantics.

**Alternative magic** `0xC0FFEEE1` + 16 bytes padding — SD cache stats; firmware responds with:
- `CACHE_COUNT:<n>` (required for app UI)
- `CACHE_HEALTH:count=<n>,crc=<failures>,recoveries=<n>,ver=<cacheVersion>` (optional telemetry)

**Alternative magic** `0xCAC4E1EF` + 16-byte key — GIF cache lookup (1.28, see the 1.28 notes at the top):
`0x01` shown from memory or SD, `0x00` send it (and the board saves that transfer).

**Alternative magic** `0xCAC4E1F1` + theme byte (`0x00` night, `0x01` day) + 15 bytes padding — board screen
theme (1.33), no reply; only after `CAPS:daynight`.

**Alternative magic** `0xCAC4E1EA` + 16 bytes padding — clear `/cache/*.bin` (and since 1.28 `/gif/*.anm`); firmware responds in order:
1) `CACHE_CLEARED` (authoritative clear ACK),
2) `CACHE_COUNT:0` (or post-clear count),
3) `CACHE_CLEAR_MS:<elapsedMs>` (timing metric).

**Notify response** (1 byte): `0x01` = image is cached on SD and was loaded; `0x00` = send image.
Firmware stores files with internal cache key version prefix (`v1_...bin`) and may keep backward compatibility with legacy unversioned entries.

On cache hit render completion, firmware also emits Message notify `CACHE_RENDERED` (authoritative board-render confirmation). Clients should prefer this over optimistic UI status.

On a hit, the `0x01` reply is sent only **after** the SD load and the full transition animation, which can take several seconds; the iOS app waits up to 8 s. If the file exists but fails to load (size/read/CRC error), firmware removes it and replies `0x00` (miss) so the client falls back to a normal image transfer.

## Image transfer (write to Image characteristic)

1. **Header**:
   - Legacy: 4-byte little-endian `uint32` payload size (random transition).
   - 5-byte header: `transitionIndex (1 byte)` + payload size `uint32` LE (4 bytes). `0xFF` keeps random transition. `0xFE` = store-only (1.9): save to SD, don't draw.
   - Compressed (1.11): 10-byte header: `transitionIndex (1)` + `0x01` (raw DEFLATE) + raw size `uint32` LE (`115200`) + packed size `uint32` LE. Only after `CAPS:deflate`.
   - JPEG (1.27): the same 10-byte header with format `0x02`; the packed size is the JPEG's size. Only after `CAPS:jpeg`.
   - Animation (1.25): 16-byte "ANIM" header, every GIF frame in one deflated body. Only after `CAPS:anim`; see "Changes in 1.25".
2. **Body**: consecutive chunks of RGB565 LE (or, after a 10-byte header, of its DEFLATE stream or its JPEG; the board inflates / decodes it before drawing). Raw and DEFLATE frames arrive already Atkinson-dithered by the phone and the board does **not** re-dither them; a JPEG (1.27) is dithered by the board after decoding. Firmware draws nothing while the frame arrives (the previous picture stays up), then draws the whole frame with the header's transition and saves the finished RGB565 to SD.

**Client cancel / new transfer:** If a client stops mid-image and later sends a new transfer, the first write must be a valid 4-byte or 5-byte header. While still receiving a partial frame, firmware treats a valid header (4/5-byte with `115200` payload, or a well-formed 10-byte header) as resync and discards the partial frame.

**Notify**: `0x01` on Image characteristic and/or UTF-8 `SUCCESS` on Message **after** firmware finishes drawing (transition) and the SD cache save for that frame. Allow for the transition: up to ~1.3 s plus ~0.4 s save after the last chunk.

**Transfer error (optional, but recommended for the iOS app):** If the frame cannot complete or must abort while the client is in “waiting for SUCCESS”, firmware should NOTIFY:

- **Message (UTF-8)**: `ERROR:` prefix (e.g. `ERROR: Buffer overflow`, `ERROR: Size mismatch`, `ERROR: Invalid image header`, `ERROR: Cache load failed`).
- **Image (1 byte)**: `0x02` (failure), sent together with or shortly after the Message so clients can **`resume(throwing:)`** instead of waiting for the ~8 s app-side timeout.

The iOS app treats both Message `ERROR:*` and Image `0x02` as an immediate failure of the in-flight transfer (same stage as SUCCESS negotiation).

**Partial receive vs cache check:** If a previous transfer was abandoned mid-chunk (`RECEIVING_DATA` with partial bytes), the next **Cache** write (lookup) is processed in `loop()` **before** hit/miss: firmware resets image receive state and discards the partial frame. Since nothing of a partial frame is ever drawn, an abandoned transfer leaves the screen unchanged.

## Heartbeat (1.7)

While a client is connected, firmware notifies UTF-8 `HB` on **Message** every **450 ms** (1 s before 2026-12-03)
(`HEARTBEAT_INTERVAL_MS` in `src/main.cpp`), from `loop()`, so it pauses while `loop()` is busy with a
cache-hit transition or SD save.

Why: iOS suspends a backgrounded app about 30 s after it leaves the foreground, which stops its Spotify
poll. With the `bluetooth-central` background mode, each notify on a subscribed characteristic wakes the
app briefly. The iOS app polls Spotify once per `HB` (skipped when its foreground poll ran in the last
0.4 s), so the display keeps up with song changes while the phone is locked, about half a second behind
at worst, like the app's own 0.45 s poll when it is open.

`HB` carries no state. Clients must not treat it as `READY`, `SUCCESS`, or a reply to any request.

## Message reference

Every UTF-8 notify the firmware sends on **Message** (`ffe4`), in `src/main.cpp`. Clients must ignore any
message they do not recognise.

| Message | When | Clients |
|---------|------|---------|
| `READY` | Connect callback (usually lost; read Status instead) | Readiness |
| `LINK:phy=<n>M,dle=<bytes>,int=<ms>,mtu=<bytes>` | When the PHY, packet length, connection interval or MTU changes, and with every stats reply (1.28) | iOS: shown in Lifetime stats. `0` = not known yet. Informational only |
| `RX:<bytes>` | During a transfer, every 2048 payload bytes received (1.29) | iOS: wakes a backgrounded send for its next burst. Not logged |
| `CAPS:rxcredit` | Stats request, after the 1.28 CAPS (1.29) | iOS: background sends wait for `RX:` instead of replied writes |
| `CAPS:l2cap:<psm>` | Stats request, after `CAPS:rxcredit` (1.30) | iOS: opens the L2CAP channel on that PSM and sends images over it |
| `CAPS:daynight` | Stats request, after `CAPS:l2cap:<psm>` (1.33) | iOS: may send the screen-theme write (`0xCAC4E1F1`, day / night) |
| `L2CAP:error` | A malformed record arrived on the channel (1.30) | iOS: closes the channel, images over GATT for this connection |
| `HB` | Every ~450 ms while connected (1 s before 1.28) | iOS: background poll tick. Not a reply to anything |
| `CACHE_HIT_MS:<ms>` | Cache hit, after SD load + transition | Telemetry only |
| `TIMES:hit look=<ms>,load=<ms>,draw=<ms>` | Cache hit, right after `CACHE_HIT_MS` (1.42) | iOS: Live transfer details. Telemetry only |
| `TIMES:new air=…,wait=…,dec=…,dith=…,draw=…,bytes=…` | Fresh frame drawn, before `SUCCESS` (1.42; `save` until 1.43) | iOS: Live transfer details. Telemetry only |
| `TRANSITION_START:<index>:<seed>:<expectedMs>:<oldBlack>[:<speedPct>]` | Right before every drawn transition starts (cache hit, fresh frame, `0xFD` photo; not `0xFE`) (1.13; `speedPct` since 1.14) | iOS: start the live mirror of the board's transition with the shared core, at that speed |
| `CAPS:fwl2cap` | Stats request, after `CAPS:fwfast` (1.43) | iOS: update pieces go over L2CAP (record `0x03`) |
| `CAPS:fwsig` | Stats request, after `CAPS:fwl2cap` (1.44) | iOS: send the 89-byte signed begin; unsigned updates are refused |
| `FW:error:unsigned` / `FW:error:old` / `FW:error:signature` | Update begin refused / signature check failed at commit (1.44) | iOS: says why; nothing changed on the box |
| `CAPS:speeds` | Stats request, next to `CAPS:transitions` (1.14) | iOS: may send the transition-speeds write this connection |
| `CAPS:t128` | Stats request, after `CAPS:speeds` (1.15) | iOS: transitions 52-116 exist; send speeds for all 117 indices |
| `CAPS:next` | Stats request, after `CAPS:t128` (1.16) | iOS: may send the one-shot next-draw transition (swap flip) |
| `CAPS:newsong` | Stats request, after `CAPS:next` (1.17) | iOS: may send the new-song cache check (orange LED) |
| `DRAWN` | A cover is fully on screen, with the green LED (1.18) | iOS: pop the "new" / "cache" word now |
| `CAPS:lights` | Stats request, after `CAPS:newsong` (1.19) | iOS: may send the 3-byte status-light write (style + loading colour) |
| `CAPS:anim` | Stats request, after `CAPS:lights`, only if the animation buffers exist (1.25) | iOS: may send 16-byte "ANIM" transfers (GIFs) |
| `CAPS:replay` | Stats request, right after `CAPS:anim` (1.26) | iOS: may send the GIF replay write (cover <-> GIF flip) |
| `CAPS:animjpeg` | Stats request, right after `CAPS:replay`, only if the decode buffers exist (1.27) | iOS: "ANIM" transfers may use format `0x02` (JPEG frames) |
| `CAPS:animdelta` | Stats request, right after `CAPS:animjpeg` (1.28) | iOS: "ANIM" transfers may use format `0x03` (changed rectangles) |
| `CAPS:animcache` | Stats request, right after `CAPS:animdelta` (1.28) | iOS: may send the GIF cache lookup (`0xCAC4E1EF` + key) for video GIFs |
| `CAPS:anim240` | Stats request, right after `CAPS:animcache` (1.31) | iOS: sends 240x240 JPEG GIFs (up to 192 frames, 4.5 MiB) |
| `TRANSITION:<name>` | Cache hit, right after `CACHE_HIT_MS`; since 1.12 also after every fresh draw, before the ACK | iOS: replayed on the cover, shown in the Live tab and the transfer log |
| `CAPS:transitions` | Stats request, next to `CAPS:deflate` (1.12) | iOS: may send the transitions mask and `0xFD` frames this connection |
| `CACHE_RENDERED` | Cache hit, after `TRANSITION` | Authoritative hit confirmation |
| `SUCCESS` | (a) after a frame's SD save, with Image `0x01`; (b) after a cache hit, right after the Cache `0x01` reply | (a) ends the transfer wait. (b) is redundant with `CACHE_RENDERED`; the iOS app accepts it only while it is waiting for a render confirmation, and ignores it otherwise |
| `CACHE_MISS_MS:<ms>` | Cache miss, before the Cache `0x00` reply | Telemetry only |
| `CAPS:deflate` | Stats request, before `CACHE_COUNT` (1.11) | iOS: may send compressed frames this connection |
| `CAPS:jpeg` | Stats request, right after `CAPS:deflate`, only if the decode buffers exist (1.27) | iOS: may send JPEG frames (format `0x02`) this connection |
| `CACHE_COUNT:<n>` | Stats request, and after a clear | Required for app UI |
| `CACHE_HEALTH:…` | Stats request | Optional telemetry |
| `CACHE_CLEARED`, `CACHE_CLEAR_MS:<ms>` | Clear request | See Cache check |
| `ERROR: <reason>` | Invalid header, size mismatch, buffer overflow, decompress failed, JPEG decode failed (1.27) (with Image `0x02`) | Fail the in-flight transfer. `ERROR: Decompress…` → send raw; `ERROR: JPEG…` → send deflated, for the rest of the connection |

Cache-hit order on the wire: `TRANSITION_START` (before the draw) → `CACHE_HIT_MS` → `TRANSITION` → `CACHE_RENDERED` → Cache `0x01` → `SUCCESS`.

Fresh-frame order (1.13): `TRANSITION_START` (before the draw) → `TRANSITION` (after draw + SD save) → Image `0x01` → `SUCCESS`.

## Image format

- 240×240 pixels, **RGB565**, **little-endian** per pixel (low byte first).

## Roadmap (not implemented)

- Track-ID-based cache filenames (P2P / dedup).
- Custom 128-bit service UUID (multi-device ambiguity).
- Standard BLE Battery Service for display battery (requires hardware).
