// ESP32 Album Art Display - Arduino_GFX Version
// Receives and displays RGB565 images from Python via Bluetooth LE
// Repo: spotify-display1 — BLE GATT contract: docs/BLE_PROTOCOL.md (keep in sync with Python + iOS)

#include <Arduino_GFX_Library.h>
#include <SD.h>
#include <FS.h>
#include <SPI.h>
#include <ctype.h>
#include <stdlib.h>
#include <vector>

// Bluetooth LE includes
// NimBLE-Arduino (since 2026-12-04, was the core's Bluedroid): needed for L2CAP channels later
// (docs/L2CAP_PLAN.md). Same GATT table and behaviour as before.
#include <NimBLEDevice.h>
#include <Preferences.h>
#include <Update.h>  // BLE_PROTOCOL 1.39: firmware from the app
#include <esp_ota_ops.h>
#include "mbedtls/ecdsa.h"   // BLE_PROTOCOL 1.44: signed updates
#include "mbedtls/sha256.h"
#include "fw_pubkey.h"       // the owner's public key (tools/fw_sign.py)
#include <esp_system.h>
// Inflate (raw DEFLATE) lives in the S3 ROM: no library, no flash cost. BLE_PROTOCOL 1.11.
#include "esp32s3/rom/miniz.h"
// JPEG covers (BLE_PROTOCOL 1.27): TJpgDec also lives in the S3 ROM. Its output is dithered by the
// shared core's tx_dither_atkinson, the same code the app runs for its cover mirror.
#include "esp32s3/rom/tjpgd.h"
#include "transitions_core.h"
#include "box_fonts.h"        // the board screens' fonts (tools/gen_box_fonts.py)

// Pin definitions for Waveshare ESP32-S3 1.3" LCD
#define TFT_BL 20
#define TFT_RST 42
#define TFT_DC 38
#define TFT_CS 39
#define TFT_MOSI 41
#define TFT_SCLK 40

// SD Card pins (dedicated SPI bus, separate from display)
#define SD_CS 17
#define SD_MISO 16
#define SD_MOSI 18
#define SD_CLK 21

// On-board WS2812B RGB LED (Waveshare schematic: GPIO15). Status light — see ledPoll().
#define STATUS_LED_PIN 15

#define DISPLAY_WIDTH 240
#define DISPLAY_HEIGHT 240
#define IMAGE_SIZE (DISPLAY_WIDTH * DISPLAY_HEIGHT * 2)
#define CACHE_KEY_VERSION 1

// Performance and timing constants
// Backlight level at power-up, before the app sends its saved slider value (out of 255).
// 180 = owner's preferred level (2026-11-22), ~70% of the panel's rated backlight current.
#define TFT_BRIGHTNESS_MAX 180
// LEDC PWM channel driving the backlight. NOT a GPIO: on Arduino-ESP32 core 2.x
// ledcWrite()/ledcSetup() take a CHANNEL (0-7 on the S3), while ledcAttachPin()
// binds that channel to the TFT_BL pin. Passing the pin number to ledcWrite()
// silently targets a nonexistent channel and the backlight never changes.
#define TFT_BL_PWM_CHANNEL 0
#define TRANSITION_WIPE_DELAY_US 500
#define CIRCULAR_WIPE_MAX_RADIUS 170

// Create display bus and display objects with higher SPI frequency
// 40 MHz: the ST7789's rated write clock is ~62.5 MHz, and 80 MHz garbled transfers (webcam +
// serial recordings 2026-11-20: covers logged as drawn never appeared, or left one line / stray
// squares). The ESP32-S3 SPI clock is 80 MHz / integer, so 40 is the fastest setting below 80.
Arduino_DataBus *bus = new Arduino_ESP32SPI(TFT_DC, TFT_CS, TFT_SCLK, TFT_MOSI, 1 /* MISO */, FSPI /* spi_num */, 40000000 /* freq 40MHz */);
// ST7789VW chip - using IPS=true (enable color inversion for correct colors)
Arduino_GFX *gfx = new Arduino_ST7789(bus, TFT_RST, 0 /* rotation */, true /* IPS */, 240, 240, 0, 0);

// Brightness control - maximum for vibrant display
// ST7789VW spec: 250 cd/m² typical luminance, 800:1 contrast ratio
int brightness = TFT_BRIGHTNESS_MAX;  // 100% brightness for maximum vibrancy

// Pre-allocated image buffers (prevents heap fragmentation), both in PSRAM.
// imageBuffer = the picture on the panel: what SD load/save and transitions use.
// rxBuffer    = where BLE chunks land. Nothing is drawn from it while it fills: a new song
//               appears only once complete (copied to imageBuffer, drawn with a transition).
//               A transfer abandoned by a skip therefore never touches the screen.
static uint16_t* imageBuffer = nullptr;
static uint16_t* rxBuffer = nullptr;
// Compressed transfers (BLE_PROTOCOL 1.11): the deflated bytes land here, loop() inflates them
// into rxBuffer once the frame is whole. The decompressor state is ~11 KB, so it lives in PSRAM,
// never on a stack (loop()'s is 8 KB; the NimBLE host task's far smaller).
static uint8_t* rxPacked = nullptr;
static tinfl_decompressor* inflator = nullptr;
// JPEG covers (BLE_PROTOCOL 1.27): the JPEG bytes land in rxPacked too. loop() decodes them into
// jpegRGB (240x240 RGB888, PSRAM), then dithers that into rxBuffer. jpegWork is TJpgDec's pool.
// Without all three the board never says CAPS:jpeg.
#define JPEG_WORK_BYTES 8192  // TJpgDec needs ~3.1 KB minimum; headroom for larger Huffman tables
static uint8_t* jpegRGB = nullptr;
static uint8_t* jpegWork = nullptr;
static int32_t ditherScratch[TX_DITHER_SCRATCH_WORDS];  // 8.6 KB, internal RAM, loop() only
// prevBuffer    = copy of the picture last drawn by a transition (the old cover), so frame-based
//                 transitions can mix old and new. imageBuffer can't serve: a cache hit loads
//                 the new cover straight into it.
// composeBuffer = scratch frame those transitions build before pushing it to the panel.
static uint16_t* prevBuffer = nullptr;
static uint16_t* composeBuffer = nullptr;

// BLE_PROTOCOL 1.25 animations (GIFs). One transfer carries every frame, deflated: it lands in
// animPacked, loop() inflates it into animFrames = [count x u16 LE delay ms][count frames, side x side
// RGB565 LE]. Frames are 120x120 (drawn doubled) or 240x240. Held in PSRAM; since 1.28 the app may ask the
// board to keep one on SD (/gif, ANIM_CACHE_MAGIC). The app only does that for GIFs made from the owner's
// own videos: GIPHY's terms forbid storing copies, so those stay PSRAM-only. Without these buffers the
// board never says CAPS:anim.
#define ANIM_MAGIC 0x4D494E41u  // "ANIM" as bytes
#define ANIM_HEADER_LEN 16
#define ANIM_MAX_FRAMES 192  // 1.31: 12.8 s at 15 fps (the app's cap); was 96
#define ANIM_MAX_RAW (2u * 1024u * 1024u)
// BLE_PROTOCOL 1.31: full-size (240x240) JPEG GIFs, up to 15 s (owner, 2026-12-04). 180 decoded frames would
// be 20 MB, so these keep only their JPEGs (animPacked, this big) and decode each frame as it plays, one frame
// ahead, into a single slot of animFrames ("streamed"). 120 px and deflate GIFs work as before.
#define ANIM_MAX_PACKED (4608u * 1024u)  // 4.5 MiB
static size_t animPackedCap = 0;  // what animPacked holds: ANIM_MAX_PACKED, or ANIM_MAX_RAW if that failed
#define ANIM_MIN_DELAY_MS 30
#define ANIM_MAX_DELAY_MS 5000
static uint8_t* animFrames = nullptr;
static uint8_t* animPacked = nullptr;
struct AnimHeader {
  uint16_t side;
  uint16_t count;
  uint32_t rawBytes;
  uint32_t packedBytes;
  uint8_t format;  // IMAGE_FORMAT_DEFLATE (1.25) or IMAGE_FORMAT_JPEG (1.27)
};
// The animation on the panel. loop() only.
static bool animActive = false;
// The LED colour of each frame (0xRRGGBB, same method as the app's AlbumLightColour), worked out once
// when a GIF arrives. With the song light on "album colour", the LED follows the frames while it plays.
static uint32_t animFrameRGB[ANIM_MAX_FRAMES];
static AnimHeader anim = {0, 0, 0, 0};
static uint16_t animIndex = 0;
static unsigned long animNextAt = 0;
// animFrames holds a whole, valid GIF (`anim`): it stays after a cover replaces it on screen, so the app can
// ask for it again (1.26 replay) until a new GIF is received or the board powers off.
static bool animValid = false;
// 1.27 JPEG GIFs are decoded as they play, not all before the first frame (owner, 2026-12-03: "load even
// faster"): the JPEGs stay in animPacked and each frame is decoded + Bayer-dithered into its animFrames slot
// the first time it is needed (or ahead of time while the board waits for the next frame). Deflate GIFs
// (1.25) are inflated whole and are all ready at once.
static bool animFrameReady[ANIM_MAX_FRAMES];
static uint32_t animJpegOff[ANIM_MAX_FRAMES];
static uint32_t animJpegLen[ANIM_MAX_FRAMES];
static bool animLazy = false;
// 1.31 streamed GIF (240 px JPEG): frames are decoded in order into one slot; animSlotFrame says which frame
// the slot holds (-1 = none).
static bool animStream = false;
static int animSlotFrame = -1;
// 1.28 delta GIFs (format 0x03): each frame is the frame before it with one rectangle replaced (x, y, w, h in
// frame pixels; w = 0: unchanged). Frame 0 is whole. For 1.27 frames the rectangle is the whole frame.
static uint8_t animRect[ANIM_MAX_FRAMES][4];
static bool animDelta = false;
// Set (the NimBLE host task) when a new GIF starts arriving in animPacked: the held JPEGs are being overwritten, so
// frames not decoded yet can no longer be, and the held GIF can't be replayed. Cleared in loop().
static volatile bool animJpegsClobbered = false;
// BLE_PROTOCOL 1.26 replay: Cache characteristic, 20 bytes: magic + frame count u16 + raw size u32 + packed
// size u32 + 6 padding. Shows the held GIF again if it is that one; replies 0x01 shown / 0x00 send it.
#define ANIM_REPLAY_MAGIC 0xCAC4E1EEu
volatile bool animReplayPending = false;
volatile uint16_t animReplayCount = 0;
volatile uint32_t animReplayRaw = 0;
volatile uint32_t animReplayPacked = 0;
// BLE_PROTOCOL 1.28 GIF cache: Cache characteristic, 20 bytes: ANIM_CACHE_MAGIC + 16-byte key (the app's MD5 of
// the GIF). The board shows it from memory (held, same key) or from /gif/<key>.anm on SD and replies 0x01;
// else replies 0x00 and saves the next "ANIM" transfer (within 5 s) under that key.
#define ANIM_CACHE_MAGIC 0xCAC4E1EFu
#define ANIM_CACHE_DIR "/gif"
#define ANIM_CACHE_MAX_FILES 64
#define ANIM_SAVE_ARM_MS 5000
volatile bool animCacheQueryPending = false;
uint8_t animCacheQueryKey[16];
// Set by loop() on a miss; taken (and cleared) by the NimBLE host task at the next "ANIM" header.
volatile bool animSaveArmed = false;
volatile unsigned long animSaveArmedAt = 0;
uint8_t animSaveKey[16];
bool rxAnimSave = false;
uint8_t rxAnimSaveKey[16];
volatile bool completedAnimSave = false;
uint8_t completedAnimSaveKey[16];
// Key of the GIF in animFrames when it came with one (cache hit or a saved transfer).
static uint8_t animHeldKey[16];
static bool animHeldKeyValid = false;
// Bumped whenever animPacked starts to be overwritten (the NimBLE host task receive, or loop() loading from SD): a save
// in progress reads animPacked, so it stops when this changes.
volatile uint32_t animPackedGen = 0;
// False whenever a non-cover screen (startup / ready / Bluetooth) is up: the old frame is then
// treated as black instead of a stale cover.
static bool panelShowsImage = false;

// ==================================================
// BLUETOOTH LE CONFIGURATION
// ==================================================

// BLE Service and Characteristic UUIDs
#define SERVICE_UUID        "0000ffe0-0000-1000-8000-00805f9b34fb"
#define STATUS_CHAR_UUID    "0000ffe1-0000-1000-8000-00805f9b34fb"
#define CACHE_CHAR_UUID     "0000ffe2-0000-1000-8000-00805f9b34fb"
#define IMAGE_CHAR_UUID     "0000ffe3-0000-1000-8000-00805f9b34fb"
#define MESSAGE_CHAR_UUID   "0000ffe4-0000-1000-8000-00805f9b34fb"
#define BRIGHTNESS_CHAR_UUID "0000ffe5-0000-1000-8000-00805f9b34fb"
#define STATUS_LED_CHAR_UUID "0000ffe6-0000-1000-8000-00805f9b34fb"

// BLE Server and Characteristics
NimBLEServer* pServer = nullptr;
NimBLECharacteristic* pStatusChar = nullptr;
NimBLECharacteristic* pCacheChar = nullptr;
NimBLECharacteristic* pImageChar = nullptr;
NimBLECharacteristic* pMsgChar = nullptr;
NimBLECharacteristic* pBrightnessChar = nullptr;

// Sends the characteristic's current value as one notify, with that value's own bytes. NimBLE's
// argument-less notify() reads the value only when it gets a buffer, so a burst (the stats reply sends ~14
// `CAPS:` lines in a row) collapsed into its last line when buffers ran out: `CAPS:jpeg` was lost and every
// new song went raw (first NimBLE flash, 2026-12-04). Out of buffers, loop() waits for the radio to free one
// (up to ~50 ms); the NimBLE host task never waits (it is the task that frees them) and drops instead.
static TaskHandle_t loopTaskHandle = nullptr;
static volatile uint32_t bleNotifyDrops = 0;
static bool bleNotify(NimBLECharacteristic* c) {
  if (!c) return false;
  const NimBLEAttValue v = c->getValue();
  for (int tries = 0;; tries++) {
    if (c->notify(v.data(), v.size())) return true;
    if (tries >= 25 || xTaskGetCurrentTaskHandle() != loopTaskHandle) {
      bleNotifyDrops++;
      return false;
    }
    delay(2);
  }
}

// Set from BLE callbacks (flag only); loop() turns it into the red status-LED blink.
volatile bool ledErrorPending = false;

/// NOTIFY: Message `ERROR:*` plus Image byte 0x02 so the phone can fail the SUCCESS wait without a 32s timeout.
static void notifyImageTransferRejected(const char* utf8message) {
  ledErrorPending = true;
  if (pMsgChar) {
    pMsgChar->setValue(utf8message);
    bleNotify(pMsgChar);
  }
  if (pImageChar) {
    uint8_t b = 0x02;
    pImageChar->setValue(&b, 1);
    bleNotify(pImageChar);
  }
}

// BLE Connection state
bool deviceConnected = false;
// BLE_PROTOCOL 1.35: last byte of the status-light write, 1 = the app is on screen. ANIM_LOOP goes out only
// then (a notify wakes a suspended app; a looping GIF would wake the phone every few seconds). 0 on disconnect.
volatile bool appOnScreen = false;
bool oldDeviceConnected = false;
// Disconnects counted by the callback. loop() compares counts, not just the flag: a connection that starts
// and ends while loop() is busy (a transition takes ~1 s) used to leave the flag where it was, so the
// disconnect path (waiting screen, advertising) never ran.
volatile uint32_t bleDisconnectCount = 0;

// Spotify brand color (vibrant dark green)
#define SPOTIFY_GREEN 0x064C  // RGB565(0, 200, 100) - vibrant dark green

// Image transfer state
enum ImageState {
    WAITING_FOR_SIZE,
    RECEIVING_DATA,
    COMPLETE
};

ImageState imageState = WAITING_FOR_SIZE;
uint32_t expectedSize = 0;
uint32_t receivedBytes = 0;
// BLE_PROTOCOL 1.29: bumped by the image callback at each transfer's first chunk, so loop() restarts its
// "RX:" count per transfer.
volatile uint32_t rxTransferSeq = 0;
#define RX_CREDIT_STEP 2048
// Frame being received is deflate-compressed or JPEG (10-byte header). Chunks go to rxPacked.
bool rxCompressed = false;
// Its 10-byte header's format byte (IMAGE_FORMAT_DEFLATE or IMAGE_FORMAT_JPEG); 0 for raw.
uint8_t rxFormat = 0;
// Snapshots of rxCompressed / rxFormat when the frame completed (callback resets state right after).
volatile bool completedCompressed = false;
volatile uint8_t completedFormat = 0;
// 1.25: the transfer being received is an animation (chunks go to animPacked), and its header.
bool rxAnim = false;
AnimHeader rxAnimHeader = {0, 0, 0, 0};
// Snapshots taken when an animation transfer completes.
volatile bool completedAnim = false;
AnimHeader completedAnimHeader = {0, 0, 0, 0};
#define IMAGE_FORMAT_DEFLATE 0x01
#define IMAGE_FORMAT_JPEG 0x02  // BLE_PROTOCOL 1.27: baseline 240x240 JPEG, decoded + dithered here
#define IMAGE_FORMAT_JPEG_DELTA 0x03  // BLE_PROTOCOL 1.28, "ANIM" only: JPEG frames as changed rectangles
uint8_t currentCacheKey[16];
// Key of the frame being received, snapshotted when its header arrives. A later cache check
// overwrites currentCacheKey, so saving with currentCacheKey could file this frame's pixels
// under the next song's key (a cache entry with a valid CRC but the wrong picture).
uint8_t transferCacheKey[16];
bool cacheHit = false;
uint8_t pendingTransition = 0xFF;  // 0xFF means random transition

// Prefetch (BLE_PROTOCOL 1.8). The app sends the NEXT queued song's cover ahead of time:
// - CACHE_PROBE_MAGIC on the Cache characteristic: "is this key on SD?" — answers 0x01/0x00 like a
//   normal check but never loads or draws (a normal check draws on a hit).
// - Image header transition byte TRANSITION_STORE_ONLY: receive and save to SD, never draw.
#define CACHE_PROBE_MAGIC 0xDEADBEE0u
#define TRANSITION_STORE_ONLY 0xFE
volatile bool cacheProbeOnly = false;  // the pending cache check is a probe
// BLE_PROTOCOL 1.17: CACHE_NEW_SONG_MAGIC = a normal cache check for a song the keychain has never
// shown (its cover may already be on SD from a queue prefetch). Same reply; the status LED shows the
// "new song" orange instead of the cache blue, then green.
#define CACHE_NEW_SONG_MAGIC 0xDEADBEE1u
volatile bool cacheCheckNewSong = false;

// BLE_PROTOCOL 1.12.
// - TRANSITION_MASK_MAGIC on the Cache characteristic: 4-byte magic + 8-byte LE bitmask (bit i = header
//   transition index i may be picked at random) + 8 padding bytes. Sent by the app on every connect.
//   Not persisted: after a power cycle every transition is allowed until the app says otherwise.
// - Image header transition byte TRANSITION_DISPLAY_ONLY: draw the frame (random enabled transition)
//   but do NOT save it to SD. Used for photo uploads.
#define TRANSITION_MASK_MAGIC 0xCAC4E1EBu
#define TRANSITION_DISPLAY_ONLY 0xFD
// Two 32-bit halves (written from the BLE callback, read in loop()); a torn update only ever mixes two
// complete masks, which is harmless.
static volatile uint32_t transitionMaskLo = 0xFFFFFFFFu;
static volatile uint32_t transitionMaskHi = 0xFFFFFFFFu;
// BLE_PROTOCOL 1.15: bits 64-127 live in the former padding. Only trusted when bit 127 is set (the app's
// "this is a 128-bit mask" flag); a 1.12-1.14 app sends zeros there and must not switch indices 64+ off.
static volatile uint32_t transitionMaskW2 = 0xFFFFFFFFu;
static volatile uint32_t transitionMaskW3 = 0xFFFFFFFFu;

// BLE_PROTOCOL 1.14 transition speeds, Cache characteristic write of 5 + N bytes:
// 4-byte magic + flags (bit 0 = random speed) + one byte per header index 0..N-1: 0 = default,
// 25...250 = that transition always runs at value/100 speed. Default = 1x, or a random speed in
// 0.4x...1.3x (owner's range, 2026-11-22) when the random flag is on. RAM only; the app re-sends it
// on every connect. N = 52 (1.14 apps) or 117 (1.15: every index through Fly Through).
#define TRANSITION_SPEEDS_MAGIC 0xCAC4E1ECu
#define TRANSITION_SPEEDS_COUNT 117
#define TRANSITION_SPEEDS_LEN_114 (5 + 52)
#define TRANSITION_SPEEDS_LEN (5 + TRANSITION_SPEEDS_COUNT)
// BLE_PROTOCOL 1.16 one-shot transition: Cache characteristic write, 20 bytes: magic + index (u8) +
// padding. The next drawn frame that would pick at random (cache hit, 0xFF or 0xFD header) uses this
// index instead, once. The app sends Card Flip before a photo <-> cover swap so the keychain flips like
// the app's card. Ignored after TRANSITION_NEXT_TTL_MS (a swap that never drew must not flip a later song).
#define TRANSITION_NEXT_MAGIC 0xCAC4E1EDu
// BLE_PROTOCOL 1.32: the phone's clock (cache characteristic, 20 bytes): magic + u32 LE Unix seconds + i32 LE
// UTC offset in seconds (east positive) + 8 bytes padding. The board has no clock of its own, so until this
// arrives its time starts at 0 on every boot and SD files are dated 1980 (owner, 2026-12-04). FAT stores local
// time, so the offset sets TZ. The callback only stores the values; loop() sets the clock.
#define CLOCK_MAGIC 0xCAC4E1F0u
// BLE_PROTOCOL 1.33: the board screens' theme (cache characteristic, 20 bytes): magic + u8 theme (0 = night,
// 1 = day) + 15 bytes padding. Kept in NVS ("screen"/"day"), default night. The callback only stores the byte;
// loop() saves it and redraws the board screen if one is up (never a cover).
#define SCREEN_THEME_MAGIC 0xCAC4E1F1u
// BLE_PROTOCOL 1.36: the song's title and artist over the cover (owner, 2026-12-06). The app lays the words out
// and sends a 1-bit mask of a full-width band (240 x rows, 30 bytes a row, MSB = leftmost pixel) in pieces on the
// cache characteristic: magic + tag (first 4 bytes of the cover's cache key) + u16 offset + u16 total + style +
// position + rows + 1 spare, then up to 480 mask bytes. total 0 = take it away. The callback only copies; loop()
// paints it on the panel (never into imageBuffer or the SD copy), only if the tag is the cover on screen.
#define SONG_TEXT_MAGIC 0xCAC4E1F2u
#define SONG_TEXT_HEADER 16
#define SONG_TEXT_MAX_ROWS 120
#define SONG_TEXT_ROW_BYTES (240 / 8)
#define SONG_TEXT_MAX_BYTES (SONG_TEXT_ROW_BYTES * SONG_TEXT_MAX_ROWS)
static uint8_t songTextRx[SONG_TEXT_MAX_BYTES];
static uint8_t songTextMask[SONG_TEXT_MAX_BYTES];
static uint8_t songTextRxTag[4];
volatile uint16_t songTextRxTotal = 0;
volatile uint8_t songTextRxStyle = 0, songTextRxPos = 0, songTextRxRows = 0;
volatile bool songTextPending = false;
// What is on the panel: the song cover's key (valid only while a song cover is up) and the band drawn over it.
static uint8_t shownSongKey[16];
static bool shownSongKeyValid = false;
static bool songTextShown = false;
static uint8_t songTextShownRows = 0, songTextShownPos = 0;
static uint16_t* songTextPx = nullptr;  // PSRAM, 240 x SONG_TEXT_MAX_ROWS
// BLE_PROTOCOL 1.37 (owner approved 2026-12-06): a richer words overlay. Magic 0xCAC4E1F3, 24-byte header
// (tag, offset, total, rows, place, dim, flags HOLD/FADE, fadeMs, bg RGB, fg RGB) then up to 480 mask bytes.
// The callback only copies; loop() composes (word pixel ? fg : dimmed art) and fades it on the panel only,
// never into imageBuffer or the SD copy. HOLD keeps one message in a PSRAM slot until its cover is drawn.
#define ST2_MAGIC 0xCAC4E1F3u
#define ST2_HEADER 24
#define ST2_MAX_BYTES 7200
struct St2Hdr {
  uint8_t tag[4];
  uint16_t total;
  uint8_t rows, place, dim, flags;
  uint16_t fadeMs;
  uint8_t bg[3], fg[3];
  // 1.38 timed words only (magic 0xCAC4E1F4)
  bool timed;
  uint16_t delayMs, holdMs;
  uint32_t endInMs;
};
// BLE_PROTOCOL 1.38 (owner approved 2026-12-08): the same words with timing, so they work with the phone asleep.
// Flags: bit0 START (delayMs after its cover is drawn), bit1 FADE, bit2 END (endInMs after the message came).
// Each time they stay holdMs, then go. 32-byte header: the 1.37 one plus delayMs, holdMs, endInMs.
#define ST3_MAGIC 0xCAC4E1F4u
#define ST3_HEADER 32
static St2Hdr tmHdr;
static uint8_t* tmMask = nullptr;  // PSRAM, ST2_MAX_BYTES: the timed words
static bool tmValid = false, tmStartDue = false, tmEndDue = false, tmHideDue = false;
static uint32_t tmStartAt = 0, tmEndAt = 0, tmHideAt = 0;
static St2Hdr st2RxHdr;
static bool st2RxBad = false;
static uint8_t* st2RxMask = nullptr;    // PSRAM, ST2_MAX_BYTES: pieces land here (callback)
static uint8_t* st2HeldMask = nullptr;  // PSRAM, ST2_MAX_BYTES: the one HOLD slot
static St2Hdr st2HeldHdr;
static bool st2HeldValid = false;
static bool st2AfterGreen = false;        // held words for the cover on screen: show as its green light starts
static uint16_t* st2Buf[2] = {nullptr, nullptr};  // PSRAM 240x240: composed words layer (current / next)
static uint16_t* st2Frame = nullptr;              // PSRAM 240x240: fade frame
static uint16_t* st2Full = nullptr;               // PSRAM 240x240: cover + held words (drawn by the cover's transition)
static int st2Cur = 0;
static bool st2Ready = false;
volatile bool st2Pending = false;
static bool st2CoverDrawn = false;  // set when a song cover was just drawn (loop only): check the held slot
static bool st2Shown = false;
static int st2ShownY0 = 0, st2ShownRows = 0;
static uint16_t st2ShownFadeMs = 0;
static bool st2ShownFade = false;
static void st2Remove(bool fade);
// Anything else is about to go on the panel: the band (and the key) no longer describe it.
static inline void songTextForget() { shownSongKeyValid = false; songTextShown = false; st2Shown = false; }
volatile uint8_t screenThemeRequested = 0;
volatile bool screenThemePending = false;
volatile uint32_t clockUnix = 0;
volatile int32_t clockOffsetSec = 0;
volatile bool clockPending = false;
#define TRANSITION_NEXT_TTL_MS 15000
static volatile uint8_t nextDrawTransition = 0xFF;
static volatile unsigned long nextDrawTransitionAt = 0;
// BLE_PROTOCOL 1.22 (ffe6 5th byte, see StatusLedCallbacks): 1 = nothing is playing on Spotify (the app
// says "Play something on Spotify"): consumer lights loop a slow rainbow while nothing else is lit, until
// 0 or a disconnect.
static volatile bool ledIdleRainbow = false;
#define TRANSITION_SPEED_RANDOM_MIN 0.4f
#define TRANSITION_SPEED_RANDOM_MAX 1.3f
static volatile uint8_t transitionSpeedPct[TRANSITION_SPEEDS_COUNT] = {0};
static volatile bool transitionSpeedRandom = false;

#include "transitions_core.h"  // TransitionType, shared with the iOS app

// Track last transition to avoid repeats
static TransitionType lastTransition = TRANSITION_COUNT;  // Invalid value initially

// Cache health/metrics counters
uint32_t cacheEntryCount = 0;
uint32_t cacheCRCErrors = 0;
uint32_t cacheRecoveries = 0;

// Cover files (2026-12-04, owner: "make cache system more efficient with subfolders", then "cache shouldnt
// be limited to 1024 covers"). FAT finds a name by reading the whole folder, so with ~320 long names in one
// folder every open / exists / rename cost ~330 ms. Covers go into 256 subfolders by the key's first byte
// (/cache/00 ... /cache/FF): ~320 per folder only at ~80,000 covers (~9 GB). Files elsewhere in /cache
// (older firmware) are not read (owner: "im going to delet emy cache so no need to move current cached");
// Clear cache deletes them. The only limit on the number of covers is the card's space.

// Forward declarations
void flushSerialInput();
void printCardInfo();
void testFileOperations();
void showTroubleshooting();
bool isCached(uint8_t* cacheKey);
bool loadFromCache(uint8_t* cacheKey);
// 1.42: step times for the app's Live log (`TIMES:` notify). Set by the image callback, read in loop().
static volatile unsigned long rxLastAirMs = 0, rxLastDoneAt = 0;
bool saveToCache(uint8_t* cacheKey, const uint16_t* src = nullptr);  // src defaults to imageBuffer
String getCacheFileNameVersioned(const uint8_t* cacheKey, uint8_t version);
bool parseCacheFilenameToKey(const String& path, uint8_t* outKey, uint8_t* outVersion);
void buildCacheIndex();
bool cacheIndexContains(const uint8_t* cacheKey);
bool cacheIndexInsert(const uint8_t* cacheKey);
bool cacheIndexRemove(const uint8_t* cacheKey);
void clearCacheIndex();
bool removeCacheFileAndIndex(const String& filename, const uint8_t* cacheKey);
void publishCacheCount();
void publishCacheStats();
void enforceCacheCapacityHook();
uint32_t computeCRC32(const uint8_t* data, size_t len);
void clearCacheDirectory();
void printRainbowText(String text, int x, int y, int textSize);
void showBootScreen();
void showWaitingScreen();
void showReadyScreen();
void showNoCardScreen();
void resetToWaitingScreen();

// BLE work flags (set by callbacks, processed in loop())
// CRITICAL: Callbacks must be lightweight to prevent the NimBLE host task stack overflow
volatile bool cacheCheckPending = false;
volatile bool statsRequestPending = false;
volatile bool clearCachePending = false;
volatile bool imageTransferComplete = false;
volatile uint32_t completedImageBytes = 0;  // Snapshot bytes received at completion

// Rainbow text animation state
int currentRainbowIndex = 0;
unsigned long lastRainbowUpdate = 0;
const unsigned long rainbowUpdateInterval = 200; // Update every 150ms (smooth wave speed)
bool showingStartupScreen = true;

// Background wake-up for the iOS app (BLE_PROTOCOL 1.7). iOS suspends the app ~30 s after it
// leaves the foreground, but a notify on a subscribed characteristic wakes it briefly. Each "HB"
// lets the app poll Spotify once, so the display keeps up while the phone is locked.
// 450 ms (was 1000 until 2026-12-03): with the app in the background, each heartbeat is what makes it check
// Spotify, so this is how soon a new song is noticed off the app. Matches the app's own 0.45 s poll.
#define HEARTBEAT_INTERVAL_MS 450
unsigned long lastHeartbeatMs = 0;

// ==================================================
// BLUETOOTH LE CALLBACK CLASSES
// ==================================================

// Decode 4 bytes from a BLE value string as a little-endian uint32
inline uint32_t decodeLE32(const std::string& value) {
    return (uint8_t)value[0]
         | ((uint8_t)value[1] << 8)
         | ((uint8_t)value[2] << 16)
         | ((uint8_t)value[3] << 24);
}

// LE PHY negotiation result (BLE 5). Set on the NimBLE host task, logged by loop().
volatile bool phyUpdatePending = false;
volatile uint8_t phyTx = 0, phyRx = 0, phyStatus = 0;

// Data length extension result (LE packet payload: 27 bytes default, 251 max).
volatile bool dleUpdatePending = false;
volatile uint16_t dleTx = 0, dleRx = 0;
volatile uint8_t dleStatus = 0;

// Connection interval. onConnect asks for 7.5–15 ms; iOS may refuse anything under 15 ms (Apple's
// accessory guidelines), and a refused request leaves the link at iOS's ~30 ms default. So loop()
// watches the outcome and, once per connection, falls back to the 15 ms request iOS accepts.
// Units: 1.25 ms (interval), 10 ms (supervision timeout).
#define CONN_INT_FAST_MIN 12          // 15 ms (was 7.5: iOS refused it, leaving ~30 ms until the fallback)
#define CONN_INT_FAST_MAX 12          // 15 ms
#define CONN_INT_SAFE 12              // 15 ms min = max: the shortest Apple-compliant request
#define CONN_SUPERVISION_TIMEOUT 400  // 4 s
volatile bool connParamsPending = false;
volatile uint8_t connParamsStatus = 0;
// What the link runs at, for one serial line and the app's `LINK:` message (2026-12-03). loop() only.
static uint8_t linkPhy = 0;
static uint16_t linkDle = 0, linkMtu = 0;
volatile uint16_t connIntervalUnits = 0;
static unsigned long connFastRequestMs = 0;  // last 15 ms request from loop() (rate limit)
volatile uint16_t peerConnHandle = 0xFFFF;  // NimBLE connection handle of the phone
volatile bool peerAddrValid = false;
// ATT MTU: iOS negotiates it after connecting, so it may change after loop()'s connect block read it.
volatile bool mtuUpdatePending = false;
volatile uint16_t mtuUpdated = 0;
bool connIntervalFallbackSent = false;  // loop() only; reset on each new connection

// NimBLE custom GAP handler (runs on the NimBLE host task: only copies values, loop() logs them).
// Same three results Bluedroid's GAP handler reported: PHY, data length, connection interval.
static int onGapEvent(ble_gap_event* event, void* arg) {
    switch (event->type) {
    case BLE_GAP_EVENT_PHY_UPDATE_COMPLETE:
        phyStatus = (uint8_t)event->phy_updated.status;
        phyTx = event->phy_updated.tx_phy;
        phyRx = event->phy_updated.rx_phy;
        phyUpdatePending = true;
        break;
    case BLE_GAP_EVENT_DATA_LEN_CHG:
        dleStatus = 0;
        dleTx = event->data_len_chg.max_tx_octets;
        dleRx = event->data_len_chg.max_rx_octets;
        dleUpdatePending = true;
        break;
    case BLE_GAP_EVENT_CONN_UPDATE: {
        connParamsStatus = (uint8_t)event->conn_update.status;
        ble_gap_conn_desc desc;
        if (ble_gap_conn_find(event->conn_update.conn_handle, &desc) == 0) connIntervalUnits = desc.conn_itvl;
        connParamsPending = true;
        break;
    }
    default:
        break;
    }
    return 0;
}

// One line with what the link runs at, on serial and as Message `LINK:phy=<1|2>M,dle=<bytes>,int=<ms>,mtu=<bytes>`
// (0 = not known yet). Sent whenever one of them changes and with every stats reply. loop() only.
static void publishLink() {
  const unsigned units = connIntervalUnits;
  char line[80];
  snprintf(line, sizeof(line), "LINK:phy=%uM,dle=%u,int=%u.%02u,mtu=%u", (unsigned)linkPhy, (unsigned)linkDle,
           (units * 125) / 100, (units * 125) % 100, (unsigned)linkMtu);
  Serial.printf("BLE link: %s\n", line + 5);
  if (deviceConnected && pMsgChar) {
    pMsgChar->setValue(line);
    bleNotify(pMsgChar);
  }
}

// ---- BLE_PROTOCOL 1.39: pairing lock and firmware update (owner, 2026-12-08) ----
// Every write (and the status read) needs a link paired with the 6-digit code on this screen, and the first phone
// that pairs becomes the owner: any other is dropped. "Forget" in the owner's app is the only way back (or a cable).
#ifndef FW_BUILD
#define FW_BUILD 0  // commit time of the last firmware change (tools/fw_version.py)
#endif
#define BOX_CHAR_UUID "0000ffe7-0000-1000-8000-00805f9b34fb"
#define BOX_OP_FW_BEGIN 0x01   // [op][size u32 LE][md5 16]
#define BOX_OP_FW_DATA 0x02    // [op][offset u32 LE][bytes]
#define BOX_OP_FW_COMMIT 0x03  // [op]
#define BOX_OP_FORGET 0x04     // [op]
#define AUTH_TIMEOUT_MS 10000
#define FW_MAX_BYTES 0x330000  // one app slot of default_8MB.csv
volatile bool linkAuthed = false;       // paired with the code, and the owner's phone
volatile uint32_t linkConnectedAt = 0;
volatile uint32_t pairCode = 0;
volatile bool pairCodePending = false, pairDonePending = false, ownerSavePending = false, ownerForgetPending = false;
static char ownerId[18] = {0};          // the owner's identity address, "" = nobody yet
static uint8_t* fwBuf = nullptr;        // PSRAM: the whole new firmware, written to flash only once complete
volatile uint32_t fwSize = 0, fwGot = 0;
static uint8_t fwMd5[16];
// Release audit 2026-12-11: a second begin used to change fwSize (and fwGot) from the Bluetooth task while fwBuf still
// had the old size, so the next pieces could be copied past its end, and loop() could free fwBuf under a copy.
// Now the begin only records a request (fwReq*), and fwBuf / fwSize / fwGot change together, only under fwMux, which
// fwPiece also holds while it copies.
static portMUX_TYPE fwMux = portMUX_INITIALIZER_UNLOCKED;
volatile uint32_t fwReqSize = 0;
static uint8_t fwReqMd5[16];
// BLE_PROTOCOL 1.44 (release audit 2026-12-11): an update must be signed with the owner's key (tools/fw_sign.py)
// and not older than this firmware. The begin carries the build number and the signature; the box hashes the image
// as it writes it to flash and checks the signature before the boot slot changes. Unsigned begins are refused.
volatile bool fwReqSigned = false;
volatile uint32_t fwReqBuild = 0;
static uint8_t fwReqSig[64];
static uint32_t fwBuild = 0;
static uint8_t fwSig[64];
static mbedtls_sha256_context fwSha;
static bool fwShaOn = false;

// True if `sig` (r || s) signs the manifest "SDFW" + build + size + SHA-256(image) with FW_SIGN_PUBKEY.
static bool fwSignatureOk(uint32_t build, uint32_t size, const uint8_t imageSha[32], const uint8_t sig[64]) {
  uint8_t m[44];
  memcpy(m, "SDFW", 4);
  for (int i = 0; i < 4; i++) { m[4 + i] = (uint8_t)(build >> (8 * i)); m[8 + i] = (uint8_t)(size >> (8 * i)); }
  memcpy(m + 12, imageSha, 32);
  uint8_t h[32];
  mbedtls_sha256(m, sizeof(m), h, 0);
  mbedtls_ecp_group grp;
  mbedtls_ecp_point q;
  mbedtls_mpi r, s;
  mbedtls_ecp_group_init(&grp);
  mbedtls_ecp_point_init(&q);
  mbedtls_mpi_init(&r);
  mbedtls_mpi_init(&s);
  bool ok = mbedtls_ecp_group_load(&grp, MBEDTLS_ECP_DP_SECP256R1) == 0 &&
            mbedtls_ecp_point_read_binary(&grp, &q, FW_SIGN_PUBKEY, sizeof(FW_SIGN_PUBKEY)) == 0 &&
            mbedtls_mpi_read_binary(&r, sig, 32) == 0 && mbedtls_mpi_read_binary(&s, sig + 32, 32) == 0 &&
            mbedtls_ecdsa_verify(&grp, h, sizeof(h), &q, &r, &s) == 0;
  mbedtls_mpi_free(&r);
  mbedtls_mpi_free(&s);
  mbedtls_ecp_point_free(&q);
  mbedtls_ecp_group_free(&grp);
  return ok;
}
static bool animSacrificed = false;      // the GIF memory was given up to fit an update: restart after a failure
static uint8_t bootCrashes = 0;          // crash resets in a row (NVS "boot"), 3 = go back to the other firmware slot
volatile bool fwBeginPending = false, fwCommitPending = false, fwBad = false;
// 1.43: the update goes to flash while it is still arriving (it used to wait for the last byte, then write ~1 MB).
static uint32_t fwFlashed = 0;           // bytes of fwBuf already handed to Update.write
static bool fwFlashing = false;          // Update.begin succeeded for this attempt
#define FW_FLASH_STEP 4096               // one flash sector per write
#define FW_FLASH_PER_PASS 4              // at most 16 KB per loop() pass, so the screen and LED keep going

// One update piece, from ffe7 (op 0x02) or an L2CAP record 0x03 (1.43). NimBLE host task: copy only.
static void fwPiece(uint32_t offset, const uint8_t* bytes, uint32_t n) {
    portENTER_CRITICAL(&fwMux);
    if (!fwBuf || offset != fwGot || n > fwSize || offset > fwSize - n) {
        fwBad = true;
    } else {
        memcpy(fwBuf + offset, bytes, n);  // at most one L2CAP record / one write (4 KB): microseconds
        fwGot = offset + n;
    }
    portEXIT_CRITICAL(&fwMux);
}

// loop() only: take fwBuf away (pieces arriving now are refused) and free it.
static void fwDropBuffer() {
    portENTER_CRITICAL(&fwMux);
    uint8_t* b = fwBuf;
    fwBuf = nullptr;
    fwSize = 0;
    fwGot = 0;
    portEXIT_CRITICAL(&fwMux);
    free(b);
}

// Server callbacks - handle connection/disconnection events
class MyServerCallbacks: public NimBLEServerCallbacks {
    uint32_t onPassKeyDisplay() override {
        pairCode = esp_random() % 1000000u;
        if (!ownerId[0]) pairCodePending = true;  // loop() draws it; with an owner a stranger must not take the screen
        return pairCode;
    }

    void onAuthenticationComplete(NimBLEConnInfo& connInfo) override {
        const std::string id = connInfo.getIdAddress().toString();
        const bool withCode = connInfo.isEncrypted() && connInfo.isAuthenticated();
        if (!withCode || (ownerId[0] && id != ownerId)) {
            Serial.println(withCode ? "BLE: not the owner's phone, dropped" : "BLE: pairing failed, dropped");
            if (connInfo.isBonded()) NimBLEDevice::deleteBond(connInfo.getIdAddress());
            NimBLEDevice::getServer()->disconnect(connInfo.getConnHandle());
            return;
        }
        if (!ownerId[0]) {
            strlcpy(ownerId, id.c_str(), sizeof(ownerId));
            ownerSavePending = true;
        }
        linkAuthed = true;
        pairDonePending = true;
    }

    void onConnect(NimBLEServer* pServer, NimBLEConnInfo& connInfo) override {
        deviceConnected = true;
        linkAuthed = false;
        linkConnectedAt = millis();
        Serial.println("BLE Client connected");

        // Keep the status value readable as 0x01. Notifications sent here are dropped because
        // the phone has not subscribed yet (it is still discovering services), so iOS reads
        // this value after subscribing instead of relying on the notify below.
        uint8_t ready = 0x01;
        pStatusChar->setValue(&ready, 1);
        bleNotify(pStatusChar);

        // Send READY message (best-effort; reaches clients that subscribe quickly)
        pMsgChar->setValue("READY");
        bleNotify(pMsgChar);
        Serial.println("BLE: Sent READY signal");
        // Display drawing is deferred to loop() — the NimBLE host task stack is small.

        // Ask the phone for a 7.5–15 ms connection interval (iOS default is ~30 ms). Image transfer
        // throughput scales with connection events: ~28 KB/s at 30 ms → one 115 KB cover took ~3.7 s.
        // If iOS refuses, loop() falls back to 15 ms (CONN_INT_SAFE).
        // Also ask for the largest LE packet (data length extension: 251-byte payloads instead of 27),
        // so each 512-byte write needs 3 radio packets instead of 19.
        // Lightweight (each call only queues a GAP request) — safe on the small host task stack.
        const uint16_t h = connInfo.getConnHandle();
        peerConnHandle = h;
        peerAddrValid = true;
        pServer->updateConnParams(h, CONN_INT_FAST_MIN, CONN_INT_FAST_MAX, 0, CONN_SUPERVISION_TIMEOUT);
        Serial.println("BLE: Requested 15 ms connection interval");
        pServer->setDataLen(h, 251);
        Serial.println("BLE: Requested 251-byte data length");
        // Ask for the LE 2M PHY (BLE 5; ESP32-S3 and iPhone 8+ support it): twice the radio bit
        // rate. The phone may decline; the outcome is logged from loop() as "BLE: PHY tx=… rx=…".
        pServer->updatePhy(h, BLE_GAP_LE_PHY_2M_MASK, BLE_GAP_LE_PHY_2M_MASK, BLE_GAP_LE_PHY_CODED_ANY);
        NimBLEDevice::startSecurity(h);  // 1.39: encrypt (known phone) or ask for the code (new one)
    }

    void onMTUChange(uint16_t MTU, NimBLEConnInfo& connInfo) override {
        mtuUpdated = MTU;
        mtuUpdatePending = true;
    }

    void onDisconnect(NimBLEServer* pServer, NimBLEConnInfo& connInfo, int reason) override {
        deviceConnected = false;
        linkAuthed = false;
        bleDisconnectCount++;
        nextDrawTransition = 0xFF;
        ledIdleRainbow = false;  // 1.22: the app sends it again after reconnecting
        appOnScreen = false;     // 1.35: the app says so again after reconnecting
        peerAddrValid = false;
        uint8_t notReady = 0x00;
        pStatusChar->setValue(&notReady, 1);
        Serial.printf("BLE Client disconnected (reason 0x%x)\n", reason);
        // Defer UI reset + advertising restart to loop() single-owner disconnect path.
    }
};

// Cache check callbacks - handle cache validation requests
// LIGHTWEIGHT: Only stores data and sets flag, returns immediately
class CacheCheckCallbacks: public NimBLECharacteristicCallbacks {
    void onWrite(NimBLECharacteristic *pCharacteristic, NimBLEConnInfo& connInfo) override {
        std::string value = pCharacteristic->getValue();

        // Transition speeds (iOS app, 1.14): the one cache-characteristic write longer than 20 bytes.
        // Only copies bytes, so it is safe on this task.
        if ((value.length() == TRANSITION_SPEEDS_LEN || value.length() == TRANSITION_SPEEDS_LEN_114) &&
            decodeLE32(value) == TRANSITION_SPEEDS_MAGIC) {
            transitionSpeedRandom = ((uint8_t)value[4] & 1u) != 0;
            const size_t n = value.length() - 5;
            for (int i = 0; i < TRANSITION_SPEEDS_COUNT; i++)
                transitionSpeedPct[i] = (size_t)i < n ? (uint8_t)value[5 + i] : 0;
            return;
        }

        // Words overlay piece (1.37): only copies bytes and sets a flag, so it is safe on this task.
        const uint32_t wordsMagic = value.length() >= ST2_HEADER ? decodeLE32(value) : 0;
        if (wordsMagic == ST2_MAGIC || (wordsMagic == ST3_MAGIC && value.length() >= ST3_HEADER)) {
            if (!st2Ready) return;
            const bool timed = wordsMagic == ST3_MAGIC;
            const size_t header = timed ? ST3_HEADER : ST2_HEADER;
            const uint8_t* v = (const uint8_t*)value.data();
            const uint16_t offset = v[8] | (v[9] << 8);
            const uint16_t total = v[10] | (v[11] << 8);
            const size_t n = value.length() - header;
            if (offset == 0) {
                const uint8_t rows = v[12], place = v[13];
                bool ok = total <= ST2_MAX_BYTES;
                if (total) ok = ok && rows >= 1 && rows <= 240 && total == rows * 30 && place <= 3 &&
                                (place != 3 || rows == 240);
                st2RxBad = !ok;
                if (ok) {
                    memcpy(st2RxHdr.tag, v + 4, 4);
                    st2RxHdr.total = total;
                    st2RxHdr.rows = rows;
                    st2RxHdr.place = place;
                    st2RxHdr.dim = v[14] > 100 ? 100 : v[14];
                    st2RxHdr.flags = v[15];
                    st2RxHdr.fadeMs = v[16] | (v[17] << 8);
                    memcpy(st2RxHdr.bg, v + 18, 3);
                    memcpy(st2RxHdr.fg, v + 21, 3);
                    st2RxHdr.timed = timed;
                    st2RxHdr.delayMs = timed ? (v[24] | (v[25] << 8)) : 0;
                    st2RxHdr.holdMs = timed ? (v[26] | (v[27] << 8)) : 0;
                    st2RxHdr.endInMs = timed ? ((uint32_t)v[28] | ((uint32_t)v[29] << 8) |
                                                ((uint32_t)v[30] << 16) | ((uint32_t)v[31] << 24)) : 0;
                }
            }
            if (st2RxBad) return;
            if ((size_t)offset + n > ST2_MAX_BYTES) return;
            if (n) memcpy(st2RxMask + offset, v + header, n);
            if ((size_t)offset + n >= st2RxHdr.total) st2Pending = true;
            return;
        }

        // Song title / artist mask piece (1.36): only copies bytes, so it is safe on this task.
        if (value.length() >= SONG_TEXT_HEADER && decodeLE32(value) == SONG_TEXT_MAGIC) {
            const uint8_t* v = (const uint8_t*)value.data();
            const uint16_t offset = v[8] | (v[9] << 8);
            const uint16_t total = v[10] | (v[11] << 8);
            const size_t n = value.length() - SONG_TEXT_HEADER;
            if (offset == 0) {
                memcpy(songTextRxTag, v + 4, 4);
                songTextRxTotal = total > SONG_TEXT_MAX_BYTES ? 0 : total;
                songTextRxStyle = v[12];
                songTextRxPos = v[13];
                songTextRxRows = v[14] > SONG_TEXT_MAX_ROWS ? 0 : v[14];
            }
            if ((size_t)offset + n <= SONG_TEXT_MAX_BYTES) memcpy(songTextRx + offset, v + SONG_TEXT_HEADER, n);
            if ((size_t)offset + n >= songTextRxTotal) songTextPending = true;
            return;
        }

        if (value.length() != 20) {
            Serial.printf("ERROR: Cache check got %d bytes, expected 20\n", value.length());
            return;
        }

        uint32_t magic = decodeLE32(value);

        // Stats request (iOS app): same 20-byte write, magic + padding — no cache key
        if (magic == 0xC0FFEEE1) {
            statsRequestPending = true;
            return;
        }

        // Enabled-transitions mask (iOS app, 1.12): magic + u64 LE bitmask + 8 bytes padding.
        // Only stores two words; nothing else to do, so it is safe on this task.
        if (magic == TRANSITION_MASK_MAGIC) {
            auto word = [&](size_t off) {
                return (uint32_t)(uint8_t)value[off] | ((uint32_t)(uint8_t)value[off + 1] << 8) |
                       ((uint32_t)(uint8_t)value[off + 2] << 16) | ((uint32_t)(uint8_t)value[off + 3] << 24);
            };
            transitionMaskLo = word(4);
            transitionMaskHi = word(8);
            if (word(16) & 0x80000000u) {  // 1.15 extended mask: bits 64-127 in bytes 12-19
                transitionMaskW2 = word(12);
                transitionMaskW3 = word(16);
            } else {
                transitionMaskW2 = 0xFFFFFFFFu;
                transitionMaskW3 = 0xFFFFFFFFu;
            }
            return;
        }

        // The phone's clock (1.32). Only stores two values; loop() sets the time.
        if (magic == CLOCK_MAGIC) {
            auto le32 = [&](size_t off) {
                return (uint32_t)(uint8_t)value[off] | ((uint32_t)(uint8_t)value[off + 1] << 8) |
                       ((uint32_t)(uint8_t)value[off + 2] << 16) | ((uint32_t)(uint8_t)value[off + 3] << 24);
            };
            clockUnix = le32(4);
            clockOffsetSec = (int32_t)le32(8);
            clockPending = true;
            return;
        }

        // Board screen theme (iOS app, 1.33). Only stores one byte; loop() saves and redraws.
        if (magic == SCREEN_THEME_MAGIC) {
            const uint8_t theme = (uint8_t)value[4];
            if (theme <= 1) {
                screenThemeRequested = theme;
                screenThemePending = true;
            }
            return;
        }

        // One-shot transition for the next draw (iOS app, 1.16). Only stores two values.
        if (magic == TRANSITION_NEXT_MAGIC) {
            nextDrawTransitionAt = millis();
            nextDrawTransition = (uint8_t)value[4];
            return;
        }

        // GIF replay (iOS app, 1.26). Only copies the identity; loop() checks and draws.
        if (magic == ANIM_REPLAY_MAGIC) {
            animReplayCount = (uint16_t)((uint8_t)value[4] | ((uint8_t)value[5] << 8));
            auto le32 = [&](size_t off) {
                return (uint32_t)(uint8_t)value[off] | ((uint32_t)(uint8_t)value[off + 1] << 8) |
                       ((uint32_t)(uint8_t)value[off + 2] << 16) | ((uint32_t)(uint8_t)value[off + 3] << 24);
            };
            animReplayRaw = le32(6);
            animReplayPacked = le32(10);
            animSaveArmed = false;
            animReplayPending = true;
            return;
        }

        // GIF cache lookup (iOS app, 1.28). Only copies the key; loop() looks and draws.
        if (magic == ANIM_CACHE_MAGIC) {
            memcpy(animCacheQueryKey, value.data() + 4, 16);
            animSaveArmed = false;
            animCacheQueryPending = true;
            return;
        }

        // Clear-cache command (iOS app): magic + 16 bytes padding
        if (magic == 0xCAC4E1EA) {
            clearCachePending = true;
            return;
        }

        if (magic != 0xDEADBEEF && magic != CACHE_PROBE_MAGIC && magic != CACHE_NEW_SONG_MAGIC) {
            Serial.printf("ERROR: Bad magic 0x%08X\n", magic);
            return;
        }

        // Extract and store cache key (next 16 bytes). A store-only transfer that follows a probe
        // snapshots this key at its header, exactly like a normal miss → transfer.
        memcpy(currentCacheKey, value.data() + 4, 16);
        animSaveArmed = false;  // a cover comes next, not the GIF the last miss was for
        cacheProbeOnly = (magic == CACHE_PROBE_MAGIC);
        cacheCheckNewSong = (magic == CACHE_NEW_SONG_MAGIC);

        // Set flag for loop() to process
        // CRITICAL: Don't do SD card/display work here - the NimBLE host task stack is tiny!
        cacheCheckPending = true;

        // Return immediately - let loop() do the heavy work
    }
};

// A frame header written to the Image characteristic (BLE_PROTOCOL 1.11):
//   4 bytes  size u32 LE                                   (legacy, random transition)
//   5 bytes  transition + size u32 LE
//  10 bytes  transition + format + raw size u32 LE + packed size u32 LE
//            format 0x01 = raw DEFLATE of the RGB565 frame (1.11)
//            format 0x02 = baseline 240x240 JPEG, decoded and Atkinson-dithered here (1.27)
// Every form describes one 115,200-byte RGB565 frame. Only the 10-byte form is compressed.
struct ImageHeader {
    uint8_t transition;
    bool compressed;
    uint32_t payloadBytes;  // bytes that follow on the wire (packed size when compressed)
    uint8_t format;         // 0 raw, IMAGE_FORMAT_DEFLATE or IMAGE_FORMAT_JPEG
};

inline uint32_t decodeLE32At(const std::string& v, size_t off) {
    return (uint8_t)v[off] | ((uint8_t)v[off + 1] << 8) | ((uint8_t)v[off + 2] << 16) | ((uint8_t)v[off + 3] << 24);
}

inline bool isImageHeaderLength(size_t n) { return n == 4 || n == 5 || n == 10; }

// True only for a well-formed header of a 240x240 frame. No allocation: safe on the NimBLE host task.
static bool parseImageHeader(const std::string& v, ImageHeader& h) {
    if (v.length() == 4) {
        h = { 0xFF, false, decodeLE32At(v, 0), 0 };
        return h.payloadBytes == IMAGE_SIZE;
    }
    if (v.length() == 5) {
        h = { (uint8_t)v[0], false, decodeLE32At(v, 1), 0 };
        return h.payloadBytes == IMAGE_SIZE;
    }
    if (v.length() == 10) {
        const uint8_t fmt = (uint8_t)v[1];
        if (fmt == IMAGE_FORMAT_DEFLATE) {
            if (!rxPacked || !inflator) return false;
        } else if (fmt == IMAGE_FORMAT_JPEG) {
            if (!rxPacked || !jpegRGB || !jpegWork) return false;
        } else {
            return false;
        }
        uint32_t rawSize = decodeLE32At(v, 2);
        uint32_t packed = decodeLE32At(v, 6);
        if (rawSize != IMAGE_SIZE || packed == 0 || packed > IMAGE_SIZE) return false;
        h = { (uint8_t)v[0], true, packed, fmt };
        return true;
    }
    return false;
}

// 1.25 animation header, 16 bytes: magic "ANIM" (u32 LE 0x4D494E41) + format (0x01 = raw DEFLATE, the
// only one) + frame side (120 or 240) + frame count u16 LE + raw size u32 LE + packed size u32 LE.
// Raw = count * 2 (delays) + count * side * side * 2. No allocation: safe on the NimBLE host task.
static bool parseAnimHeader(const std::string& v, AnimHeader& a) {
    if (v.length() != ANIM_HEADER_LEN || decodeLE32At(v, 0) != ANIM_MAGIC) return false;
    if (!animFrames || !animPacked || !inflator) return false;
    a.format = (uint8_t)v[4];
    if (a.format == IMAGE_FORMAT_JPEG || a.format == IMAGE_FORMAT_JPEG_DELTA) {
        if (!jpegRGB || !jpegWork) return false;
    } else if (a.format != IMAGE_FORMAT_DEFLATE) {
        return false;
    }
    a.side = (uint8_t)v[5];
    a.count = (uint16_t)((uint8_t)v[6] | ((uint8_t)v[7] << 8));
    a.rawBytes = decodeLE32At(v, 8);
    a.packedBytes = decodeLE32At(v, 12);
    if (a.side != 120 && a.side != 240) return false;
    if (a.count < 1 || a.count > ANIM_MAX_FRAMES) return false;
    const uint32_t expected = (uint32_t)a.count * 2u + (uint32_t)a.count * a.side * a.side * 2u;
    if (a.rawBytes != expected) return false;
    if (a.side == 240 && a.format != IMAGE_FORMAT_DEFLATE) {
        // 1.31 streamed: never decoded whole, so only the JPEGs must fit.
        if (animPackedCap < ANIM_MAX_PACKED) return false;
        return a.packedBytes > 0 && a.packedBytes <= animPackedCap;
    }
    if (a.rawBytes > ANIM_MAX_RAW) return false;
    return a.packedBytes > 0 && a.packedBytes <= ANIM_MAX_RAW;
}

// Inflates a whole raw-DEFLATE stream into `out`. loop() only. True only if the stream ends cleanly
// with exactly `expected` bytes.
static bool inflateInto(const uint8_t* in, size_t inBytes, uint8_t* out, size_t expected, size_t* outBytes) {
    *outBytes = 0;
    if (!in || !out || !inflator || inBytes == 0) return false;
    tinfl_init(inflator);
    size_t inSize = inBytes;
    size_t outSize = expected;
    // Whole input present (no HAS_MORE_INPUT); output buffer holds the whole result.
    tinfl_status st = tinfl_decompress(inflator, in, &inSize, out, out, &outSize,
                                       TINFL_FLAG_USING_NON_WRAPPING_OUTPUT_BUF);
    *outBytes = outSize;
    return st == TINFL_STATUS_DONE && outSize == expected;
}

// Inflates one raw-DEFLATE frame (BLE_PROTOCOL 1.11) into `out` (IMAGE_SIZE bytes). ~10-30 ms.
static bool inflateFrame(const uint8_t* in, size_t inBytes, uint8_t* out, size_t* outBytes) {
    return inflateInto(in, inBytes, out, IMAGE_SIZE, outBytes);
}

// --- JPEG covers (BLE_PROTOCOL 1.27). loop() only. ---
struct JpegSource { const uint8_t* data; size_t len; size_t pos; };

// TJpgDec input: hands over the next n bytes (or skips them when buf is NULL).
static UINT jpegInput(JDEC* jd, BYTE* buf, UINT n) {
    JpegSource* src = (JpegSource*)jd->device;
    size_t left = src->len - src->pos;
    if (n > left) n = (UINT)left;
    if (buf) memcpy(buf, src->data + src->pos, n);
    src->pos += n;
    return n;
}

// Size of the picture being decoded (jpegRGB's stride). Set by decodeJpegRGB.
static int jpegOutW = DISPLAY_WIDTH, jpegOutH = DISPLAY_HEIGHT;

// TJpgDec output: one decoded block of RGB888, copied into its place in jpegRGB.
static UINT jpegOutput(JDEC* jd, void* bitmap, JRECT* r) {
    (void)jd;
    const uint8_t* in = (const uint8_t*)bitmap;
    const size_t w = (size_t)(r->right - r->left + 1);
    for (int y = r->top; y <= r->bottom; y++) {
        if (y >= jpegOutH) break;
        size_t n = w;
        if (r->left + n > (size_t)jpegOutW) n = jpegOutW - r->left;
        memcpy(jpegRGB + ((size_t)y * jpegOutW + r->left) * 3, in, n * 3);
        in += w * 3;
    }
    return 1;
}

// Decodes a baseline JPEG of exactly w x h into jpegRGB (RGB888). False for anything else.
static bool decodeJpegRGB(const uint8_t* in, size_t inBytes, int w, int h) {
    if (!in || !jpegRGB || !jpegWork || inBytes == 0) return false;
    JDEC jd;
    JpegSource src = { in, inBytes, 0 };
    JRESULT rc = jd_prepare(&jd, jpegInput, jpegWork, JPEG_WORK_BYTES, &src);
    if (rc != JDR_OK) {
        Serial.printf("JPEG: prepare failed (%d)\n", (int)rc);
        return false;
    }
    if ((int)jd.width != w || (int)jd.height != h) {
        Serial.printf("JPEG: %ux%u, expected %dx%d\n", (unsigned)jd.width, (unsigned)jd.height, w, h);
        return false;
    }
    jpegOutW = w;
    jpegOutH = h;
    rc = jd_decomp(&jd, jpegOutput, 0);
    if (rc != JDR_OK) {
        Serial.printf("JPEG: decode failed (%d)\n", (int)rc);
        return false;
    }
    return true;
}

// Decodes a 240x240 baseline JPEG and Atkinson-dithers it into `out` (IMAGE_SIZE bytes, LE RGB565).
// False (and `out` untouched) for anything else: wrong size, progressive, damaged.
static bool decodeJpegFrame(const uint8_t* in, size_t inBytes, uint8_t* out, unsigned long* decodeMs,
                            unsigned long* ditherMs) {
    unsigned long t0 = millis();
    if (!decodeJpegRGB(in, inBytes, DISPLAY_WIDTH, DISPLAY_HEIGHT)) return false;
    unsigned long t1 = millis();
    tx_dither_atkinson(jpegRGB, 3, out, ditherScratch);
    *decodeMs = t1 - t0;
    *ditherMs = millis() - t1;
    return true;
}

static uint32_t frameGlowColour(const uint16_t* px, size_t pixels);

// Decodes frame i of the held GIF into its animFrames slot (a 1.27 JPEG frame, or a 1.28 rectangle over the
// frame before) and works out its LED colour. loop() only. A frame that can't be decoded shows the frame
// before it.
static void animDecodeOne(uint16_t i) {
    const size_t px = (size_t)anim.side * anim.side;
    // Streamed (1.31): one slot, which holds frame i - 1 when frame i is a delta (see animEnsureFrame).
    uint16_t* slot = (uint16_t*)(animFrames + (size_t)anim.count * 2) + (animStream ? 0 : (size_t)i * px);
    const uint8_t rx = animRect[i][0], ry = animRect[i][1], rw = animRect[i][2], rh = animRect[i][3];
    const bool whole = rx == 0 && ry == 0 && rw == anim.side && rh == anim.side;
    bool ok = false;
    if (!whole) {
        // 1.28 delta: start from the frame before (always ready, see animEnsureFrame), then patch it.
        if (!animStream) memcpy(slot, slot - px, px * 2);
        if (rw == 0) {
            ok = true;  // unchanged
        } else if (!animJpegsClobbered && decodeJpegRGB(animPacked + animJpegOff[i], animJpegLen[i], rw, rh)) {
            tx_dither_bayer_rect(jpegRGB, 3, rw, rh, rx, ry, (uint8_t*)slot, anim.side);
            ok = true;
        }
        if (!ok) Serial.printf("Animation: delta frame %u not decodable, keeping frame %u\n", (unsigned)i,
                               (unsigned)(i - 1));
        ok = true;  // the copy of the frame before stands in
    } else if (!animJpegsClobbered) {
        ok = decodeJpegRGB(animPacked + animJpegOff[i], animJpegLen[i], anim.side, anim.side);
        if (ok) tx_dither_bayer(jpegRGB, 3, anim.side, anim.side, (uint8_t*)slot);
    }
    if (!ok && animStream) {
        Serial.printf("Animation: frame %u not decodable, keeping the frame before\n", (unsigned)i);  // slot unchanged
    } else if (!ok) {
        // Damaged frame, or its JPEG is gone: repeat the nearest earlier ready frame (or black).
        int prev = (int)i - 1;
        while (prev >= 0 && !animFrameReady[prev]) prev--;
        if (prev >= 0) memcpy(slot, (uint16_t*)(animFrames + (size_t)anim.count * 2) + (size_t)prev * px, px * 2);
        else memset(slot, 0, px * 2);
        Serial.printf("Animation: frame %u not decodable, repeating frame %d\n", (unsigned)i, prev);
    }
    animFrameRGB[i] = frameGlowColour(slot, px);
    if (animStream) animSlotFrame = i;
    else animFrameReady[i] = true;
}

// Makes frame i of the held GIF ready in animFrames. A 1.28 delta frame needs every frame before it first.
static void animEnsureFrame(uint16_t i) {
    if (i >= anim.count) return;
    if (animStream) {
        // In order only: a delta frame patches the frame before. Playback asks for the next frame (or frame 0,
        // which is whole); anything else (rare) decodes from frame 0 up.
        if (animSlotFrame == (int)i) return;
        const bool whole = !animDelta || i == 0;
        if (!whole && animSlotFrame != (int)i - 1) {
            for (uint16_t j = 0; j < i; j++) animDecodeOne(j);
        }
        animDecodeOne(i);
        return;
    }
    if (animFrameReady[i]) return;
    if (animDelta) {
        for (uint16_t j = 1; j < i; j++) {
            if (!animFrameReady[j]) animDecodeOne(j);
        }
    }
    animDecodeOne(i);
}

// Decodes the next not-yet-ready frame of a playing JPEG GIF, if any. loop() only, when there is time.
static bool animDecodeAhead() {
    if (animStream) {
        // The slot is free once its frame is on the panel (imageBuffer): decode the next one into it now.
        const uint16_t next = (uint16_t)((animIndex + 1) % anim.count);
        if (animSlotFrame == (int)next) return false;
        animEnsureFrame(next);
        return true;
    }
    if (!animLazy) return false;
    for (uint16_t k = 1; k <= anim.count; k++) {
        const uint16_t i = (uint16_t)((animIndex + k) % anim.count);
        if (!animFrameReady[i]) {
            animEnsureFrame(i);
            return true;
        }
    }
    animLazy = false;  // every frame decoded: the JPEGs are no longer needed
    return false;
}

// 1.27 JPEG animation body in `in` (packed bytes): count x u16 delay ms, count x u32 JPEG length, then
// the JPEGs back to back. Copies the delays into `out` (the same layout a 1.25 inflate gives), records
// where each JPEG is, and decodes only frame 0 now; the rest are decoded as they play (animEnsureFrame).
// `anim` must already be `a`. False if the table doesn't add up or frame 0 doesn't decode.
static bool prepareJpegAnimation(const uint8_t* in, size_t inBytes, const AnimHeader& a, uint8_t* out) {
    const size_t c = a.count;
    const bool delta = a.format == IMAGE_FORMAT_JPEG_DELTA;
    const size_t rec = delta ? 8 : 4;  // 1.28: x, y, w, h (u8) before each length
    const size_t table = c * 2 + c * rec;
    if (inBytes < table) return false;
    size_t at = table;
    for (size_t i = 0; i < c; i++) {
        const uint8_t* r = in + c * 2 + i * rec;
        uint8_t x = 0, y = 0, w = (uint8_t)a.side, h = (uint8_t)a.side;
        if (delta) {
            x = r[0]; y = r[1]; w = r[2]; h = r[3];
            r += 4;
        }
        const uint32_t len = r[0] | (r[1] << 8) | (r[2] << 16) | ((uint32_t)r[3] << 24);
        if (delta) {
            if (i == 0 && (x != 0 || y != 0 || w != a.side || h != a.side)) return false;
            if ((w == 0) != (len == 0)) return false;
            if (w != 0 && (h == 0 || x + w > a.side || y + h > a.side)) return false;
        } else if (len == 0) {
            return false;
        }
        if (len > inBytes - at) return false;
        animRect[i][0] = x; animRect[i][1] = y; animRect[i][2] = w; animRect[i][3] = h;
        animJpegOff[i] = (uint32_t)at;
        animJpegLen[i] = len;
        animFrameReady[i] = false;
        at += len;
    }
    if (at != inBytes) return false;
    memcpy(out, in, c * 2);  // delays
    animJpegsClobbered = false;
    animDelta = delta;
    animLazy = true;
    animStream = a.side == DISPLAY_WIDTH;  // 1.31
    animSlotFrame = 0;
    if (!decodeJpegRGB(in + animJpegOff[0], animJpegLen[0], a.side, a.side)) return false;
    const size_t px = (size_t)a.side * a.side;
    uint16_t* slot0 = (uint16_t*)(out + c * 2);
    tx_dither_bayer(jpegRGB, 3, a.side, a.side, (uint8_t*)slot0);
    animFrameRGB[0] = frameGlowColour(slot0, px);
    animFrameReady[0] = true;
    return true;
}

// Starts receiving a 1.25 animation (header already validated). the NimBLE host task: only sets state.
static void beginAnimReceive(const AnimHeader& a) {
    pendingTransition = TRANSITION_DISPLAY_ONLY;  // drawn with a random transition, never saved
    expectedSize = a.packedBytes;
    rxCompressed = true;
    rxFormat = 0;
    rxAnim = true;
    rxAnimHeader = a;
    animJpegsClobbered = true;  // animPacked is about to be overwritten (see animEnsureFrame)
    animPackedGen++;
    // 1.28: this is the GIF the last cache miss was for (if it came soon enough): save it once it's whole.
    rxAnimSave = animSaveArmed && (millis() - animSaveArmedAt) < ANIM_SAVE_ARM_MS;
    animSaveArmed = false;
    if (rxAnimSave) memcpy(rxAnimSaveKey, animSaveKey, 16);
    receivedBytes = 0;
    imageState = RECEIVING_DATA;
    Serial.printf("BLE: Expecting animation, %u frames %ux%u, %u bytes (format %u)%s\n", (unsigned)a.count,
                  (unsigned)a.side, (unsigned)a.side, (unsigned)a.packedBytes, (unsigned)a.format,
                  rxAnimSave ? ", will save to SD" : "");
}

// Image transfer callbacks - handle image data reception
// LIGHTWEIGHT: Only receives data and sets flag, heavy work done in loop()
// Where an image write came from (BLE_PROTOCOL 1.30). GATT writes to ffe3 carry no kind, so a header is told
// apart from data by its length and state, as always. L2CAP records say which they are.
#define IMG_WRITE_GATT 0
#define IMG_WRITE_HEADER 1  // L2CAP record 0x01: exactly the bytes an ffe3 header write carries
#define IMG_WRITE_DATA 2    // L2CAP record 0x02: payload bytes
#define L2_REC_FW_DATA 3    // L2CAP record 0x03 (1.43): a firmware piece, [offset u32 LE][bytes], as ffe7 op 0x02
volatile uint32_t l2capStaleChunks = 0;  // data records with no transfer open (after a cache-check reset)

// One image write: an ffe3 write, or one L2CAP record. Runs on the NimBLE host task (both callbacks do):
// only parses and copies, loop() does the rest.
static void imageWrite(const std::string& value, uint8_t kind) {
        ImageHeader hdr;

        AnimHeader animHdr;

        if (imageState == WAITING_FOR_SIZE) {
            // Data of a transfer a cache check already reset (it was still on its way in the channel).
            if (kind == IMG_WRITE_DATA) {
                l2capStaleChunks++;
                return;
            }
            // 1.25 animation header (16 bytes, "ANIM" magic).
            if (value.length() == ANIM_HEADER_LEN && decodeLE32At(value, 0) == ANIM_MAGIC) {
                if (parseAnimHeader(value, animHdr)) {
                    beginAnimReceive(animHdr);
                } else {
                    Serial.println("ERROR: Bad animation header");
                    notifyImageTransferRejected("ERROR: Invalid animation header");
                }
                return;
            }
            if (!isImageHeaderLength(value.length())) {
                Serial.printf("ERROR: Expected 4/5/10-byte header, got %d\n", value.length());
                notifyImageTransferRejected("ERROR: Invalid image header");
                return;
            }
            if (!parseImageHeader(value, hdr)) {
                Serial.printf("ERROR: Bad %d-byte image header\n", value.length());
                notifyImageTransferRejected(value.length() == 10 ? "ERROR: Invalid image header"
                                                                 : "ERROR: Size mismatch");
                imageState = WAITING_FOR_SIZE;  // Reset
                return;
            }

            pendingTransition = hdr.transition;
            expectedSize = hdr.payloadBytes;
            rxCompressed = hdr.compressed;
            rxFormat = hdr.format;
            rxAnim = false;
            Serial.printf("BLE: Expecting %u bytes%s\n", (unsigned)expectedSize,
                          rxFormat == IMAGE_FORMAT_JPEG ? " (jpeg)" : (rxCompressed ? " (deflate)" : ""));
            memcpy(transferCacheKey, currentCacheKey, sizeof(transferCacheKey));
            receivedBytes = 0;
            imageState = RECEIVING_DATA;

        } else if (imageState == RECEIVING_DATA) {
            // New animation header mid-stream (1.25): same resync as an image header.
            if (kind != IMG_WRITE_DATA && value.length() == ANIM_HEADER_LEN && parseAnimHeader(value, animHdr)) {
                Serial.println("BLE: Animation header (resync) — discarding partial transfer");
                memcpy(transferCacheKey, currentCacheKey, sizeof(transferCacheKey));
                imageTransferComplete = false;
                completedImageBytes = 0;
                beginAnimReceive(animHdr);
                return;
            }
            // New image header mid-stream: client cancelled and started a fresh transfer
            if (kind != IMG_WRITE_DATA && isImageHeaderLength(value.length()) && parseImageHeader(value, hdr)) {
                Serial.println("BLE: Image header (resync) — discarding partial frame");
                pendingTransition = hdr.transition;
                expectedSize = hdr.payloadBytes;
                rxCompressed = hdr.compressed;
                rxFormat = hdr.format;
                rxAnim = false;
                memcpy(transferCacheKey, currentCacheKey, sizeof(transferCacheKey));
                receivedBytes = 0;
                // Prevent a stale completion from a prior partial frame from firing in loop().
                imageTransferComplete = false;
                completedImageBytes = 0;
                return;
            }

            // An L2CAP header record that is not a valid header: reject, as a bad first header would be.
            if (kind == IMG_WRITE_HEADER) {
                Serial.printf("ERROR: Bad %d-byte header record mid-transfer\n", value.length());
                notifyImageTransferRejected("ERROR: Invalid image header");
                imageState = WAITING_FOR_SIZE;
                receivedBytes = 0;
                return;
            }

            // Subsequent writes are image data chunks
            size_t chunkSize = value.length();
            // Audit 2026-12-11: loop() can reset the transfer while this task is here (a cache check during a GIF
            // upload), so read the shared state once and check the copy against the buffer it really lands in.
            const uint32_t expNow = expectedSize, gotNow = receivedBytes;
            const bool animNow = rxAnim, packedNow = rxCompressed;
            uint8_t* const dstNow = animNow ? animPacked : (packedNow ? rxPacked : (uint8_t*)rxBuffer);
            const size_t capNow = animNow ? animPackedCap : (size_t)IMAGE_SIZE;
            if (!dstNow || expNow == 0 || chunkSize > capNow || gotNow > capNow - chunkSize) {
                notifyImageTransferRejected("ERROR: Buffer overflow");
                imageState = WAITING_FOR_SIZE;
                receivedBytes = 0;
                return;
            }

            if (receivedBytes + chunkSize > expectedSize) {
                Serial.println("ERROR: Buffer overflow");
                notifyImageTransferRejected("ERROR: Buffer overflow");
                imageState = WAITING_FOR_SIZE;  // Reset
                receivedBytes = 0;
                return;
            }

            // Copy chunk to the receive buffer (memcpy is fast, safe in callback). Never imageBuffer:
            // that holds the last complete picture, which loop() may be reading for a transition.
            // First chunk of this transfer: start the on-air clock (logged when the last chunk lands).
            static unsigned long rxFirstChunkMs = 0;
            if (receivedBytes == 0) {
              rxFirstChunkMs = millis();
              rxTransferSeq++;
            }
            memcpy(dstNow + gotNow, value.data(), chunkSize);
            receivedBytes = gotNow + chunkSize;

            // Log progress (every 10KB or final)
            if (receivedBytes % 10240 == 0 || receivedBytes == expectedSize) {
                uint8_t progress = expectedSize ? (uint8_t)((uint64_t)receivedBytes * 100 / expectedSize) : 0;
                Serial.printf("BLE Progress: %d%%\n", progress);
            }

            // Check if complete
            if (receivedBytes == expectedSize) {
                const unsigned long airMs = millis() - rxFirstChunkMs;
                Serial.printf("BLE: Image transfer complete, %u bytes in %lu ms (%lu KB/s)\n", (unsigned)receivedBytes,
                              airMs, airMs ? (unsigned long)receivedBytes * 1000UL / 1024UL / airMs : 0UL);
                rxLastAirMs = airMs;            // 1.42 TIMES: on-air time and when the last byte landed
                rxLastDoneAt = millis();
                completedImageBytes = receivedBytes;
                completedCompressed = rxCompressed;
                completedFormat = rxFormat;
                completedAnim = rxAnim;
                completedAnimHeader = rxAnimHeader;
                completedAnimSave = rxAnim && rxAnimSave;
                if (completedAnimSave) memcpy(completedAnimSaveKey, rxAnimSaveKey, 16);
                rxAnimSave = false;

                // Set flag for loop() to handle inflate/display/save
                // CRITICAL: Don't do display/SD card work here - the NimBLE host task stack is tiny!
                imageTransferComplete = true;

                // Reset state immediately to prevent buffer overflow from late chunks
                imageState = WAITING_FOR_SIZE;
                receivedBytes = 0;
                expectedSize = 0;
                rxCompressed = false;
                rxFormat = 0;
                rxAnim = false;

                // Return immediately - let loop() do the heavy work
            }
        }
}

class ImageTransferCallbacks: public NimBLECharacteristicCallbacks {
    void onWrite(NimBLECharacteristic *pCharacteristic, NimBLEConnInfo& connInfo) override {
        imageWrite(pCharacteristic->getValue(), IMG_WRITE_GATT);
    }
};

// ---- BLE_PROTOCOL 1.30: image transfers over an L2CAP channel (docs/L2CAP_PLAN.md) ----
// The app opens PSM L2CAP_PSM after `CAPS:l2cap:<psm>` and sends what it would write to ffe3 as records
// [kind u8][len u16 LE][len bytes]; kind 0x01 = header, 0x02 = data. iOS cuts the stream into SDUs anywhere,
// so records are put back together here. Everything else (cache checks, RX:, ACK, settings) stays on GATT:
// GATT notifies wake a suspended app, channel data does not (spike, 2026-12-04).
#define L2CAP_PSM 0x0081
#define L2CAP_SDU_MTU 5000   // largest SDU the board takes (as in the spike: 68 KB/s with the phone locked)
#define L2CAP_REC_MAX 4096   // largest record payload
static uint8_t l2RecHdr[3];
static uint8_t l2RecHdrHave = 0;
static uint8_t l2RecKind = 0;
static uint16_t l2RecLen = 0;
static std::string l2Rec;           // capacity reserved once in setupBLE(): no allocation per record
volatile bool l2capOpen = false;
volatile bool l2capEventPending = false;
volatile uint16_t l2capPeerMtu = 0;
volatile bool l2capBroken = false;  // a malformed record: framing is lost, so ignore the channel until it reopens
volatile uint32_t l2capSdus = 0;

class L2capCallbacks : public NimBLEL2CAPChannelCallbacks {
    // Audit 2026-12-11: the library accepts any channel by default, so a stranger nearby could take the only slot
    // (COC_MAX_NUM 1) and reset the record parser. Only a link that finished pairing with the owner may open it.
    bool shouldAcceptConnection(NimBLEL2CAPChannel* channel) override {
        return deviceConnected && linkAuthed && channel && channel->getConnHandle() == peerConnHandle;
    }
    void onConnect(NimBLEL2CAPChannel* channel, uint16_t negotiatedMTU) override {
        l2RecHdrHave = 0;
        l2Rec.clear();
        l2capBroken = false;
        l2capPeerMtu = negotiatedMTU;
        l2capOpen = true;
        l2capEventPending = true;
    }
    void onRead(NimBLEL2CAPChannel* channel, std::vector<uint8_t>& data) override {
        l2capSdus++;
        if (l2capBroken || !linkAuthed || !channel || channel->getConnHandle() != peerConnHandle) return;
        size_t i = 0;
        while (i < data.size()) {
            if (l2RecHdrHave < 3) {
                l2RecHdr[l2RecHdrHave++] = data[i++];
                if (l2RecHdrHave < 3) continue;
                l2RecKind = l2RecHdr[0];
                l2RecLen = (uint16_t)(l2RecHdr[1] | (l2RecHdr[2] << 8));
                if ((l2RecKind != IMG_WRITE_HEADER && l2RecKind != IMG_WRITE_DATA && l2RecKind != L2_REC_FW_DATA) ||
                    l2RecLen == 0 ||
                    l2RecLen > L2CAP_REC_MAX) {
                    l2capBroken = true;  // loop() reports it; the app falls back to GATT
                    l2capEventPending = true;
                    return;
                }
                l2Rec.clear();
                continue;
            }
            const size_t take = std::min((size_t)(l2RecLen - l2Rec.size()), data.size() - i);
            l2Rec.append(reinterpret_cast<const char*>(data.data() + i), take);
            i += take;
            if (l2Rec.size() == l2RecLen) {
                if (l2RecKind == L2_REC_FW_DATA) {
                    const uint8_t* r = (const uint8_t*)l2Rec.data();
                    if (l2RecLen > 4) {
                        fwPiece((uint32_t)r[0] | ((uint32_t)r[1] << 8) | ((uint32_t)r[2] << 16) | ((uint32_t)r[3] << 24),
                                r + 4, l2RecLen - 4);
                    } else {
                        fwBad = true;
                    }
                } else {
                    imageWrite(l2Rec, l2RecKind);
                }
                l2RecHdrHave = 0;
            }
        }
    }
    void onDisconnect(NimBLEL2CAPChannel* channel) override {
        l2capOpen = false;
        l2capEventPending = true;
    }
};
static L2capCallbacks l2capCallbacks;

// Status LED brightness from the app (BLE_PROTOCOL 1.13, ffe6): 0..255 of the STATUS_LED_MAX cap,
// so the app can never push the LED past ~59%. 255 = the full cap (default), 0 = LED always off.
// Callback only stores the byte; loop() picks it up on the next LED update.
volatile uint8_t statusLedLevel = 255;
// BLE_PROTOCOL 1.19: the same write may carry 3 bytes [level, style, loading colour]. Style 0 = consumer
// lights (default), 1 = developer lights (the per-song blue / orange / green). Colour 0-5 = blue, purple,
// white, amber, pink, teal; 1.20 adds 6-10 orange, yellow, cyan, lavender, coral and 11 rainbow. loop() saves style + colour in NVS when they change.
#define LED_STYLE_CONSUMER 0
#define LED_STYLE_DEVELOPER 1
#define LED_LOAD_COLOURS 15  // 0-10 solid colours, 11 = rainbow (1.20), 12 = custom RGB (1.23), 13 = gradient (1.24), 14 = none (1.34)
#define LED_LOAD_RAINBOW 11
#define LED_LOAD_CUSTOM 12
#define LED_LOAD_GRADIENT 13
#define LED_LOAD_NONE 14  // 1.34: no loading light (the song light stays, or the LED stays dark)
// BLE_PROTOCOL 1.24: byte 13 = gradient colour count (0-6), then that many RGB triples. Loading colour 13
// fades through them in a loop.
#define LED_GRADIENT_MAX 6
volatile uint8_t ledGradientCount = 0;
volatile uint32_t ledGradient[LED_GRADIENT_MAX] = {0};
volatile uint8_t ledStyle = LED_STYLE_CONSUMER;
volatile uint8_t ledLoadColour = 0;
// BLE_PROTOCOL 1.23 (bytes 6-12, consumer lights only): what the light does while a song plays and nothing
// else is lit. Mode 0 = off (as before), 1 = slow rainbow, 2 = a static colour, 3 = the album's colour (the
// app works it out per cover and sends it the same way as 2). Bytes 7-9 = that colour's RGB; bytes 10-12 =
// the custom loading colour's RGB (loading colour 12).
#define LED_SONG_OFF 0
#define LED_SONG_RAINBOW 1
#define LED_SONG_COLOUR 2
#define LED_SONG_ALBUM 3
// BLE_PROTOCOL 1.34: mode 4 = fade between the song colours that follow the gradient block (count + RGB
// triples), a few seconds each. A pre-1.34 board reads 4 as off.
#define LED_SONG_FADE 4
volatile uint8_t ledSongMode = LED_SONG_OFF;
volatile uint8_t ledSongFadeCount = 0;
volatile uint32_t ledSongFade[LED_GRADIENT_MAX] = {0};
// BLE_PROTOCOL 1.34: rainbow speeds, after the song fade colours: loading rainbow turn in 100 ms steps,
// song rainbow turn in 1 s steps (0 = the default).
#define LED_LOAD_RAINBOW_DEFAULT_MS 800
#define LED_SONG_RAINBOW_DEFAULT_MS 8000
volatile uint32_t ledLoadRainbowMs = LED_LOAD_RAINBOW_DEFAULT_MS;
volatile uint32_t ledSongRainbowMs = LED_SONG_RAINBOW_DEFAULT_MS;
volatile uint32_t ledSongRGB = 0xFFFFFF;
// Album colour worked out on the board from the cover it just drew (2026-12-03), same method as the
// app's AlbumLightColour (frameGlowColour). In mode 3 it wins over the app's colour, which only arrives
// after the app has the cover's picture: waiting for it showed the previous song's colour first.
static uint32_t ledBoardAlbumRGB = 0xFFFFFF;
static bool ledBoardAlbumValid = false;
volatile uint32_t ledLoadCustomRGB = 0x0050FF;
volatile bool ledSongChanged = false;  // show the new song light at once if nothing else is lit
volatile bool ledPrefsDirty = false;
volatile bool ledStyleChanged = false;   // drop what the other style was showing
volatile bool ledColourChanged = false;  // consumer: preview the new loading colour (two pulses)
// BLE_PROTOCOL 1.21: optional 4th byte. 1 = keep pulsing the loading colour (the app's colour picker is
// open) until 0, the next cache check, a disconnect or 2 minutes.
volatile bool ledPreviewHold = false;
volatile bool ledPreviewHoldChanged = false;

class StatusLedCallbacks: public NimBLECharacteristicCallbacks {
    void onWrite(NimBLECharacteristic *pCharacteristic, NimBLEConnInfo& connInfo) override {
        std::string value = pCharacteristic->getValue();
        if (value.length() != 1 && value.length() < 3) return;
        statusLedLevel = (uint8_t)value[0];
        if (value.length() >= 5) ledIdleRainbow = (uint8_t)value[4] != 0;
        if (value.length() >= 9) {
            const uint8_t mode = (uint8_t)value[5] <= LED_SONG_FADE ? (uint8_t)value[5] : LED_SONG_OFF;
            const uint32_t rgb = ((uint32_t)(uint8_t)value[6] << 16) | ((uint32_t)(uint8_t)value[7] << 8) |
                                 (uint8_t)value[8];
            if (mode != ledSongMode || rgb != ledSongRGB) {
                // Album colour per cover: the board already uses its own (ledBoardAlbumRGB), so a new
                // colour from the app must not restart the fade-in. Nor must a new static colour (owner,
                // 2026-12-06: sliding across the colour wheel restarted the light each step): the LED
                // glides from the old colour to the new one (ledGlide in ledUpdate's LED_OFF).
                const bool onlyColour = mode == ledSongMode &&
                                        (mode == LED_SONG_COLOUR || (mode == LED_SONG_ALBUM && ledBoardAlbumValid));
                ledSongMode = mode;
                ledSongRGB = rgb;
                if (!onlyColour) ledSongChanged = true;
            }
        }
        if (value.length() >= 12) {
            const uint32_t rgb = ((uint32_t)(uint8_t)value[9] << 16) | ((uint32_t)(uint8_t)value[10] << 8) |
                                 (uint8_t)value[11];
            if (rgb != ledLoadCustomRGB) {
                ledLoadCustomRGB = rgb;
                if (ledLoadColour == LED_LOAD_CUSTOM) ledColourChanged = true;  // preview the new custom colour
            }
        }
        if (value.length() >= 13) {
            const uint8_t n = (uint8_t)value[12] <= LED_GRADIENT_MAX ? (uint8_t)value[12] : LED_GRADIENT_MAX;
            if (value.length() >= 13u + 3u * n) {
                bool changed = n != ledGradientCount;
                for (uint8_t i = 0; i < n; i++) {
                    const size_t o = 13 + 3 * i;
                    const uint32_t rgb = ((uint32_t)(uint8_t)value[o] << 16) | ((uint32_t)(uint8_t)value[o + 1] << 8) |
                                         (uint8_t)value[o + 2];
                    if (rgb != ledGradient[i]) changed = true;
                    ledGradient[i] = rgb;
                }
                ledGradientCount = n;
                if (changed && ledLoadColour == LED_LOAD_GRADIENT) ledColourChanged = true;
                // 1.34: song fade colours right after the gradient: count (0-6), then RGB triples.
                const size_t g = 13u + 3u * n;
                if (value.length() >= g + 1) {
                    const uint8_t m = (uint8_t)value[g] <= LED_GRADIENT_MAX ? (uint8_t)value[g] : LED_GRADIENT_MAX;
                    if (value.length() >= g + 1 + 3u * m) {
                        bool fadeChanged = m != ledSongFadeCount;
                        for (uint8_t i = 0; i < m; i++) {
                            const size_t o = g + 1 + 3 * i;
                            const uint32_t rgb = ((uint32_t)(uint8_t)value[o] << 16) |
                                                 ((uint32_t)(uint8_t)value[o + 1] << 8) | (uint8_t)value[o + 2];
                            if (rgb != ledSongFade[i]) fadeChanged = true;
                            ledSongFade[i] = rgb;
                        }
                        ledSongFadeCount = m;
                        // Changed fade colours glide in (ledGlide) without restarting the light.
                        (void)fadeChanged;
                        const size_t r = g + 1 + 3u * m;
                        if (value.length() >= r + 2) {
                            const uint8_t lr = (uint8_t)value[r], sr = (uint8_t)value[r + 1];
                            const uint32_t loadMs = lr ? (uint32_t)lr * 100u : LED_LOAD_RAINBOW_DEFAULT_MS;
                            const uint32_t songMs = sr ? (uint32_t)sr * 1000u : LED_SONG_RAINBOW_DEFAULT_MS;
                            if (loadMs != ledLoadRainbowMs && ledLoadColour == LED_LOAD_RAINBOW) ledColourChanged = true;
                            ledLoadRainbowMs = loadMs;
                            ledSongRainbowMs = songMs;
                            if (value.length() >= r + 3) appOnScreen = (uint8_t)value[r + 2] != 0;  // 1.35
                        }
                    }
                }
            }
        }
        if (value.length() >= 4) {
            const bool hold = (uint8_t)value[3] != 0;
            if (hold != ledPreviewHold) {
                ledPreviewHold = hold;
                ledPreviewHoldChanged = true;
            }
        }
        if (value.length() >= 3) {
            const uint8_t style = (uint8_t)value[1] == LED_STYLE_DEVELOPER ? LED_STYLE_DEVELOPER : LED_STYLE_CONSUMER;
            const uint8_t colour = (uint8_t)value[2] < LED_LOAD_COLOURS ? (uint8_t)value[2] : 0;
            if (style != ledStyle || colour != ledLoadColour) {
                if (style != ledStyle) ledStyleChanged = true;
                if (colour != ledLoadColour) ledColourChanged = true;
                ledStyle = style;
                ledLoadColour = colour;
                ledPrefsDirty = true;
            }
        }
    }
};

// 1.39: firmware update and "forget this phone". Only copies bytes and sets flags.
class BoxCallbacks: public NimBLECharacteristicCallbacks {
    void onWrite(NimBLECharacteristic *pCharacteristic, NimBLEConnInfo& connInfo) override {
        const std::string value = pCharacteristic->getValue();
        const uint8_t* v = (const uint8_t*)value.data();
        const size_t len = value.length();
        if (!len) return;
        // 21 bytes = unsigned (1.39, refused since 1.44); 89 = + build u32 LE + signature r || s (1.44).
        if (v[0] == BOX_OP_FW_BEGIN && (len == 21 || len == 89)) {
            if (fwBeginPending || fwCommitPending) return;  // loop() has not taken the last one yet
            fwReqSize = (uint32_t)v[1] | ((uint32_t)v[2] << 8) | ((uint32_t)v[3] << 16) | ((uint32_t)v[4] << 24);
            memcpy(fwReqMd5, v + 5, 16);
            fwReqSigned = len == 89;
            if (fwReqSigned) {
                fwReqBuild = (uint32_t)v[21] | ((uint32_t)v[22] << 8) | ((uint32_t)v[23] << 16) | ((uint32_t)v[24] << 24);
                memcpy(fwReqSig, v + 25, 64);
            }
            fwBeginPending = true;  // loop() sets up the buffer; pieces are refused until it has
        } else if (v[0] == BOX_OP_FW_DATA && len > 5) {
            const uint32_t offset = (uint32_t)v[1] | ((uint32_t)v[2] << 8) | ((uint32_t)v[3] << 16) | ((uint32_t)v[4] << 24);
            fwPiece(offset, v + 5, (uint32_t)(len - 5));
        } else if (v[0] == BOX_OP_FW_COMMIT) {
            fwCommitPending = true;
        } else if (v[0] == BOX_OP_FORGET) {
            ownerForgetPending = true;
        }
    }
};

class BrightnessCallbacks: public NimBLECharacteristicCallbacks {
    void onWrite(NimBLECharacteristic *pCharacteristic, NimBLEConnInfo& connInfo) override {
        std::string value = pCharacteristic->getValue();
        if (value.length() != 1) {
            Serial.printf("ERROR: Brightness write got %d bytes, expected 1\n", value.length());
            return;
        }
        brightness = (uint8_t)value[0];
        ledcWrite(TFT_BL_PWM_CHANNEL, brightness);
        Serial.printf("BLE: Brightness set to %d\n", brightness);
    }
};

// ==================================================
// RAINBOW TEXT HELPER
// ==================================================

// Rainbow color palette (RGB565)
uint16_t rainbowColors[] = {
  0xF800,    // Red
  0xFA00,    // Red-Orange
  0xFC00,    // Orange-Red
  0xFD20,    // Orange
  0xFE60,    // Light Orange
  0xFEA0,    // Yellow-Orange
  0xFFE0,    // Yellow
  0xDFE0,    // Yellow-Lime
  0xAFE5,    // Yellow-Green (Lime)
  0x5FE8,    // Lime-Green
  0x07E0,    // Green
  0x07E8,    // Green-Cyan
  0x07EF,    // Cyan-Green
  0x07F7,    // Light Cyan
  0x07FF,    // Cyan
  0x041F,    // Sky Blue
  0x021F,    // Light Blue
  0x001F,    // Blue
  0x2010,    // Blue-Indigo
  0x4810,    // Indigo
  0x6810,    // Deep Indigo
  0x780F,    // Deep Purple
  0xA00F,    // Purple
  0xF81F,    // Magenta
  0xFC1F,    // Pink
  0xF81A,    // Hot Pink
};

// Function to print text with rainbow colors
void printRainbowText(String text, int x, int y, int textSize) {
  int colorIndex = 0;  // Start with the first color in the array
  gfx->setTextSize(textSize);  // Set the text size

  // Loop through each character in the string and apply a different color
  for (int i = 0; i < text.length(); i++) {
    gfx->setTextColor(rainbowColors[colorIndex]);  // Set the color for the character
    gfx->setCursor(x + i * (6 * textSize), y);  // Adjust horizontal position based on character width
    gfx->print(text.charAt(i));  // Print the character

    // Move to the next color in the rainbow
    colorIndex++;
    if (colorIndex >= sizeof(rainbowColors) / sizeof(rainbowColors[0])) {
      colorIndex = 0;  // Loop back to the first color
    }
  }
}

// ==================================================
// TRANSITION FUNCTIONS: the transitions themselves live in the shared core
// (SpotifyDisplay.swiftpm/Sources/TransitionsCore, built here by src/transitions_core_fw.cpp and
// also compiled by the iOS app so it can mirror the board). Add new transitions there.
// ==================================================

// ==================================================
// LINE-BY-LINE DISPLAY FUNCTION
// ==================================================

void drawImageLineByLine(uint16_t* buffer, int16_t x, int16_t y, int16_t width, int16_t height) {
  Serial.printf("Drawing image line-by-line: %dx%d at (%d,%d)\n", width, height, x, y);

  // Draw the image line by line from top to bottom
  // This creates a visible wipe effect as the new album art appears
  for (int16_t row = 0; row < height; row++) {
    // Draw one horizontal line at a time
    // buffer + (row * width) points to the start of this row's pixel data
    gfx->draw16bitRGBBitmap(x, y + row, buffer + (row * width), width, 1);

    // Small delay to make line-by-line effect visible (~240ms total for 240 lines)
    delayMicroseconds(1000);  // 1ms per line
  }

  Serial.println("Line-by-line drawing complete!");
}

// ==================================================
// RANDOM TRANSITION SELECTOR
// ==================================================

// Name the firmware announces (TRANSITION:<name>); the table lives in the shared core.
String getTransitionName(TransitionType transition) { return String(tx_name((int)transition)); }

static TransitionType resolveRetired(TransitionType t) { return (TransitionType)tx_resolve((int)t); }

// Board side of the shared transition core: draws go to the panel, waits are real.
static void fwBitmap(void*, int16_t x, int16_t y, const uint16_t* px, int16_t w, int16_t h) {
  gfx->draw16bitRGBBitmap(x, y, (uint16_t*)px, w, h);
}
static void fwPixel(void*, int16_t x, int16_t y, uint16_t c) { gfx->drawPixel(x, y, c); }
// Speed of the transition being drawn (1.14). The core already scales pauses and frame counts; for
// the older drawn transitions (< Card Stack) most of the time is drawing, so when slowing down the
// board also stretches each step's drawing time here.
static float fwSpeed = 1.0f;
static bool fwStretchDrawing = false;
static uint32_t fwStepStartUs = 0;
static void ledUpdate();  // status LED, defined below; also stepped during transitions
static void ledApplyDrawStart();  // cache hit: light the LED together with TRANSITION_START (below)
// Serial `bench` (2026-12-11): the slowest drawing step (work between two pauses) of the transition being timed.
static bool txBenchOn = false;
static uint32_t txBenchWorstUs = 0, txBenchWaitUs = 0;
static void fwWaitUs(void*, uint32_t us) {
  if (txBenchOn) {
    const uint32_t work = micros() - fwStepStartUs;
    if (work > txBenchWorstUs) txBenchWorstUs = work;
    txBenchWaitUs += us;
  }
  ledUpdate();  // loop() is blocked while a transition draws: animate the LED between its frames
  if (fwStretchDrawing && fwSpeed < 1.0f) {
    const uint32_t work = micros() - fwStepStartUs;
    us += (uint32_t)((float)work * (1.0f / fwSpeed - 1.0f));
  }
  if (us >= 1000) delay(us / 1000);  // the old delay(ms) calls yielded to FreeRTOS; keep that
  if (us % 1000) delayMicroseconds(us % 1000);
  fwStepStartUs = micros();
}
static void* fwAllocLarge(void*, size_t bytes) { return ps_malloc(bytes); }
static const TxPanel FW_PANEL = { nullptr, fwBitmap, fwPixel, fwWaitUs, fwAllocLarge };

// Last measured draw time per transition index since boot, normalised to 1x speed (ms, 0 = never
// drawn). TRANSITION_START's expectedMs is this divided by the speed used, so the app paces its mirror.
static uint16_t transitionLastMs[TRANSITION_COUNT] = {0};

// 1.14: the speed for this draw. A per-transition setting wins; otherwise random, uniform in
// 0.4x-1.3x (owner's range), when the app turned it on; otherwise 1x.
// The cover being drawn is a new song (a fresh song transfer, or the 1.17 new-song cache check): its
// transition runs at the top of the speed range, so new songs land fast (owner's request 2026-11-22).
// Set by loop() just before the draw, cleared right after.
static bool drawingNewSong = false;

static float pickTransitionSpeed(int drawn) {
  // A speed the person set (per transition, or the app's Slow / Fast for all) wins, new songs included
  // (owner, 2026-11-23: Slow must slow everything). Otherwise new songs land fast.
  if (drawn >= 0 && drawn < TRANSITION_SPEEDS_COUNT) {
    const uint8_t pct = transitionSpeedPct[drawn];
    if (pct >= 25) return (float)pct / 100.0f;
  }
  if (drawingNewSong) return TRANSITION_SPEED_RANDOM_MAX;
  if (transitionSpeedRandom) {
    const float u = (float)(esp_random() % 10001u) / 10000.0f;
    return TRANSITION_SPEED_RANDOM_MIN + u * (TRANSITION_SPEED_RANDOM_MAX - TRANSITION_SPEED_RANDOM_MIN);
  }
  return 1.0f;
}

// BLE_PROTOCOL 1.13: "a transition is starting now". Sent from loop() (via runTransition), never
// from a BLE callback. `drawn` is the index tx_run will actually draw.
static void announceTransitionStart(int drawn, uint32_t seed, bool oldBlack, float speed) {
  if (!pMsgChar) return;
  char msg[72];
  // 1.14 appends <speedPct>; expectedMs is already for this speed.
  const unsigned expected = (unsigned)((float)transitionLastMs[drawn] / speed + 0.5f);
  snprintf(msg, sizeof(msg), "TRANSITION_START:%d:%lu:%u:%d:%u", drawn, (unsigned long)seed,
           expected, oldBlack ? 1 : 0, (unsigned)(speed * 100.0f + 0.5f));
  pMsgChar->setValue(msg);
  bleNotify(pMsgChar);
}

static bool renderBoardScreenTo(uint16_t* buf);

// Draw `buffer` (the new cover) with transition `t`. Frame-composed transitions read the old
// cover from prevBuffer. Afterwards prevBuffer holds the new cover for the next transition.
static void runTransition(TransitionType t, uint16_t* buffer, int width, int height) {
  const bool canCompose = prevBuffer && composeBuffer;
  // No cover up: the old picture is the board's own screen (its logo or "play something"), so the first cover
  // comes out of what is really on the panel, as the app's mirror does (owner, 2026-12-06). Black only when
  // no such screen is known. BLE_PROTOCOL: oldBlack stays 0 then; the app renders the same screen.
  bool oldBlack = false;
  if (canCompose && !panelShowsImage && !renderBoardScreenTo(prevBuffer)) {
    memset(prevBuffer, 0, IMAGE_SIZE);  // old = black, not a stale cover
    oldBlack = true;
  }
  const uint16_t* oldB = canCompose ? prevBuffer : nullptr;
  // Resync the panel's drawing rectangle. Arduino_ST7789 skips CASET/RASET when the window equals
  // the last one it sent; if one of those commands was ever garbled on the wire, every later
  // same-sized draw went to the wrong rectangle (whole covers missing, single lines) until a
  // differently-sized draw happened. A 1x1 write here makes the next draw resend both. The pixel is
  // the new cover's own (0,0), which the transition paints anyway.
  gfx->drawPixel(0, 0, buffer[0]);
  const uint32_t seed = esp_random();
  // Announce what will actually draw: retired slots resolve to their twin, and without the two
  // compose buffers the frame-composed ones (>= Card Stack) fall back to Wipe Up, as in tx_run.
  int drawn = tx_resolve((int)t);
  if (drawn < 0 || drawn >= TRANSITION_COUNT || (!canCompose && drawn >= TRANSITION_CARD_STACK))
    drawn = TRANSITION_WIPE_BOTTOM;
  const float speed = pickTransitionSpeed(drawn);
  announceTransitionStart(drawn, seed, oldBlack, speed);
  ledApplyDrawStart();
  Serial.printf("Transition speed: %.2fx\n", speed);
  // The shared core (SpotifyDisplay.swiftpm/Sources/TransitionsCore) draws it, exactly as the app does.
  tx_set_speed(speed);
  fwSpeed = speed;
  fwStretchDrawing = drawn < TRANSITION_CARD_STACK;
  fwStepStartUs = micros();
  const unsigned long drawStart = millis();
  drawn = tx_run(&FW_PANEL, (int)t, oldB, buffer, canCompose ? composeBuffer : nullptr, seed);
  const unsigned long drawMs = millis() - drawStart;
  fwStretchDrawing = false;
  tx_set_speed(1.0f);
  if (drawn >= 0 && drawn < TRANSITION_COUNT) {
    const float ms1x = (float)drawMs * speed;  // normalised to 1x
    transitionLastMs[drawn] = ms1x > 65535.0f ? 0xFFFF : (uint16_t)ms1x;
  }
  if (canCompose) memcpy(prevBuffer, buffer, IMAGE_SIZE);
  panelShowsImage = true;
  Serial.println("Transition complete!");
}

// True if the app left transition `t` switched on (BLE_PROTOCOL 1.12 mask, 128 bits since 1.15).
static bool transitionEnabled(int t) {
  if (t < 0 || t >= TRANSITION_COUNT) return false;
  if (t < 32) return (transitionMaskLo >> t) & 1u;
  if (t < 64) return (transitionMaskHi >> (t - 32)) & 1u;
  if (t < 96) return (transitionMaskW2 >> (t - 64)) & 1u;
  return (transitionMaskW3 >> (t - 96)) & 1u;
}

static TransitionType pickEnabledTransition(bool quickOnly);  // defined after QUICK_TRANSITIONS

String drawImageWithRandomTransition(uint16_t* buffer, int width, int height) {
  // Pick a random live, enabled transition (skip retired slots and the last one used)
  TransitionType transition = pickEnabledTransition(false);

  lastTransition = transition;
  String transitionName = getTransitionName(transition);
  Serial.printf("Using transition: %s\n", transitionName.c_str());
  runTransition(transition, buffer, width, height);
  return transitionName;
}

// The fast transitions (measured draw time in brackets). Until 2026-11-22 new songs used only these;
// now every frame picks from the full enabled set and this list only backs `quick` callers.
static const TransitionType QUICK_TRANSITIONS[] = {
  TRANSITION_RANDOM_BLOCKS,   // ~130 ms
  TRANSITION_WIPE_BOTTOM,     // ~160 ms ("Wipe Up")
  TRANSITION_VENETIAN_V,      // ~160 ms
  TRANSITION_CHECKERBOARD,    // ~240 ms
  TRANSITION_ZOOM_BLOCKS,     // ~255 ms
  TRANSITION_VERTICAL_SPLIT,  // ~315 ms
  // Threshold-map quick set: 10 composed frames each, estimated ~130-160 ms (not yet measured).
  TRANSITION_QUICK_IRIS,
  TRANSITION_DIAMOND_IRIS,
  TRANSITION_HEART_IRIS,
  TRANSITION_CLOCK_SWEEP,
  TRANSITION_BOW_TIE,
  TRANSITION_WIND,
  TRANSITION_POLKA_DOTS,
  TRANSITION_RAIN_COLUMNS,
  TRANSITION_WAVE_WIPE,
  TRANSITION_VENETIAN_H,
  TRANSITION_SPIRAL_IN,
  TRANSITION_LUMA_WIPE,
};

// Picks a random transition that is live, enabled and (when there is a choice) not the last one used.
// `quickOnly` restricts it to QUICK_TRANSITIONS; if none of those is enabled it falls back to any enabled
// one, because an explicit choice in the app beats the "fast for new songs" preference. If the mask
// leaves nothing enabled at all, everything is allowed (never get stuck without a transition).
// Shuffle bag: every enabled transition is drawn once before any of them repeats, so back-to-back
// swaps (photo <-> cover, skip after skip) always look different (owner's request 2026-11-22).
// Bit i set = index i already drawn this round (128 bits: indices run to 116). RAM only; a new round
// starts when the bag runs dry.
static uint64_t transitionBag[2] = {0, 0};
static inline bool bagHas(int t) { return (transitionBag[t >> 6] >> (t & 63)) & 1ULL; }
static inline void bagAdd(int t) { transitionBag[t >> 6] |= 1ULL << (t & 63); }

static TransitionType pickEnabledTransition(bool quickOnly) {
  const int quickN = sizeof(QUICK_TRANSITIONS) / sizeof(QUICK_TRANSITIONS[0]);
  auto isQuick = [quickN](int t) {
    // 1.15 threshold-map variants cost the same as the quick set's own maps.
    if (t >= TRANSITION_VARIANT_FIRST && t <= TRANSITION_VARIANT_LAST) return true;
    if (t >= TRANSITION_STRIPS && t <= TRANSITION_GLITTER) return true;
    for (int i = 0; i < quickN; i++) if ((int)QUICK_TRANSITIONS[i] == t) return true;
    return false;
  };
  for (int pass = 0; pass < 4; pass++) {
    // pass 0: enabled (+quick), not drawn yet this round, not the last one.
    // pass 1: the round is used up: enabled (+quick), not the last one; the bag restarts.
    // pass 2: same, repeats allowed (only one transition is on).
    // pass 3: enabled at any speed (only reached when quickOnly found nothing).
    TransitionType cand[TRANSITION_COUNT];
    int n = 0;
    for (int t = 0; t < TRANSITION_COUNT; t++) {
      if (isRetiredTransition((TransitionType)t) || !transitionEnabled(t)) continue;
      if (pass < 3 && quickOnly && !isQuick(t)) continue;
      if (pass == 0 && bagHas(t)) continue;
      if (pass <= 1 && (TransitionType)t == lastTransition) continue;
      cand[n++] = (TransitionType)t;
    }
    if (n > 0) {
      if (pass >= 1) transitionBag[0] = transitionBag[1] = 0;  // new round
      // Hardware RNG directly (BT is on, so it is truly random); Arduino's random() falls back to a
      // seeded rand() if anything ever calls randomSeed().
      TransitionType pick = cand[esp_random() % (uint32_t)n];
      bagAdd((int)pick);
      Serial.printf("Transition pick: %s (%d) from %d left in this round, pass %d\n",
                    getTransitionName(pick).c_str(), (int)pick, n, pass);
      return pick;
    }
  }
  // Nothing enabled: allow every live transition except the last one used.
  TransitionType t;
  do { t = (TransitionType)(esp_random() % (uint32_t)TRANSITION_COUNT); }
  while (isRetiredTransition(t) || t == lastTransition);
  return t;
}

String drawImageWithQuickTransition(uint16_t* buffer, int width, int height) {
  TransitionType transition = pickEnabledTransition(true);
  lastTransition = transition;
  String transitionName = getTransitionName(transition);
  Serial.printf("Using transition: %s (quick, new song)\n", transitionName.c_str());
  runTransition(transition, buffer, width, height);
  return transitionName;
}

// True if the app's mask leaves at least one live transition switched on.
static bool anyTransitionEnabled() {
  for (int t = 0; t < TRANSITION_COUNT; t++)
    if (!isRetiredTransition((TransitionType)t) && transitionEnabled(t)) return true;
  return false;
}

// BLE_PROTOCOL 1.13: every transition switched off in the app = the new cover appears at once, no
// animation. Announced as TRANSITION_START index 255 so the app's mirror cuts too.
#define TRANSITION_NONE_INDEX 255
static String drawWithoutTransition(uint16_t* buffer, int width, int height) {
  const bool canCompose = prevBuffer && composeBuffer;
  const bool oldBlack = canCompose && !panelShowsImage;
  gfx->drawPixel(0, 0, buffer[0]);  // panel-window resync, see runTransition
  if (pMsgChar) {
    char msg[48];
    snprintf(msg, sizeof(msg), "TRANSITION_START:%d:0:0:%d", TRANSITION_NONE_INDEX, oldBlack ? 1 : 0);
    pMsgChar->setValue(msg);
    bleNotify(pMsgChar);
  }
  ledApplyDrawStart();
  gfx->draw16bitRGBBitmap(0, 0, buffer, width, height);
  if (canCompose) memcpy(prevBuffer, buffer, IMAGE_SIZE);
  panelShowsImage = true;
  Serial.println("Using transition: None (all switched off in the app)");
  return "None";
}

// `quick`: when no transition is forced, pick from QUICK_TRANSITIONS (fresh transfers).
String drawImageWithTransitionChoice(uint16_t* buffer, int width, int height, uint8_t transitionChoice,
                                     bool quick = false) {
  songTextForget();
  // 1.16: a one-shot index from the app (photo <-> cover swap) wins over a random pick, once.
  if (transitionChoice == 0xFF || transitionChoice >= (uint8_t)TRANSITION_COUNT) {
    const uint8_t next = nextDrawTransition;
    const bool fresh = millis() - nextDrawTransitionAt < TRANSITION_NEXT_TTL_MS;
    nextDrawTransition = 0xFF;
    if (next < (uint8_t)TRANSITION_COUNT && fresh && !isRetiredTransition((TransitionType)next)) {
      transitionChoice = next;
      Serial.println("One-shot transition from the app (swap)");
    }
  }
  if (transitionChoice == 0xFF || transitionChoice >= (uint8_t)TRANSITION_COUNT) {
    if (!anyTransitionEnabled()) return drawWithoutTransition(buffer, width, height);
    return quick ? drawImageWithQuickTransition(buffer, width, height)
                 : drawImageWithRandomTransition(buffer, width, height);
  }

  TransitionType forced = resolveRetired((TransitionType)transitionChoice);
  String transitionName = getTransitionName(forced);
  Serial.printf("Using forced transition: %s (%u)\n", transitionName.c_str(), (unsigned)transitionChoice);
  lastTransition = forced;
  runTransition(forced, buffer, width, height);
  return transitionName;
}

// ==================================================
// FULL-SCREEN FILL HELPER
// ==================================================

// Full-screen fills reuse the panel window of the last full-frame draw (Arduino_ST7789 skips CASET/RASET
// when the window is unchanged). If one of those commands was garbled, the white fill went to the wrong
// rectangle and only the small text writes landed: the waiting text showed over the old cover after a
// disconnect. A 1x1 write first forces the next draw to resend the window (same trick as runTransition).
static void fillScreenResynced(uint16_t color) {
    gfx->drawPixel(0, 0, color);
    gfx->fillScreen(color);
}

// The box's own screens draw through these, so the same code can draw a screen into a 240 x 240 buffer
// instead of the panel (`boxCanvas`): for the boot intro's frames (one write each, no flicker) and as the
// old picture of the transition into the first cover (`renderBoardScreenTo`).
static uint16_t* boxCanvas = nullptr;

static void boxFillRect(int16_t x, int16_t y, int16_t w, int16_t h, uint16_t c) {
    if (!boxCanvas) { gfx->fillRect(x, y, w, h, c); return; }
    for (int16_t yy = max<int16_t>(0, y); yy < min<int16_t>(DISPLAY_HEIGHT, y + h); yy++)
        for (int16_t xx = max<int16_t>(0, x); xx < min<int16_t>(DISPLAY_WIDTH, x + w); xx++)
            boxCanvas[yy * DISPLAY_WIDTH + xx] = c;
}

static void boxBlit(int16_t x, int16_t y, const uint16_t* px, int16_t w, int16_t h) {
    if (!boxCanvas) { gfx->draw16bitRGBBitmap(x, y, (uint16_t*)px, w, h); return; }
    for (int16_t yy = 0; yy < h; yy++) {
        const int16_t Y = y + yy;
        if (Y < 0 || Y >= DISPLAY_HEIGHT) continue;
        for (int16_t xx = 0; xx < w; xx++) {
            const int16_t X = x + xx;
            if (X < 0 || X >= DISPLAY_WIDTH) continue;
            boxCanvas[Y * DISPLAY_WIDTH + X] = px[yy * w + xx];
        }
    }
}

static void boxFillScreen(uint16_t c) {
    if (!boxCanvas) { fillScreenResynced(c); return; }
    for (int32_t i = 0; i < DISPLAY_WIDTH * DISPLAY_HEIGHT; i++) boxCanvas[i] = c;
}

// RGB565 halfway colours, k 0..1.
static uint16_t box565Lerp(uint16_t a, uint16_t b, float k) {
    if (k <= 0) return a;
    if (k >= 1) return b;
    const int ar = a >> 11, ag = (a >> 5) & 0x3F, ab = a & 0x1F;
    const int br = b >> 11, bg = (b >> 5) & 0x3F, bb = b & 0x1F;
    return (uint16_t)(((int)(ar + (br - ar) * k + 0.5f) << 11) | ((int)(ag + (bg - ag) * k + 0.5f) << 5) |
                      (int)(ab + (bb - ab) * k + 0.5f));
}

// ==================================================
// BOARD SCREENS ("the box" brand, 2026-12-04)
// ==================================================
// Black and white only; colour only for status (blue = Bluetooth / searching, green = connected, red = error).
// Square corners. The logo is a hollow square with a small square low right inside it (the app's logo), white
// on night / #111111 on day. No progress bar and no drawn "light" (the back LED shows loading).
// Day / night comes from the app (BLE_PROTOCOL 1.33), kept in NVS, default night.
// Figma "the box" device screens (owner, 2026-12-05: "same as figma"): the app's fonts (Space Grotesk Bold,
// Geist Mono) rendered anti-aliased from src/box_fonts.h, and Figma's colours.
#define BOX_NIGHT_BG  0x0861   // #0E0E0C
#define BOX_NIGHT_FG  0xFFFF   // white
#define BOX_NIGHT_SUB 0xFFFF   // white (owner, 2026-12-06: no grey on night; was #8C897F)
#define BOX_DAY_BG    0xFFFF   // white
#define BOX_DAY_FG    0x1082   // #111111
#define BOX_DAY_SUB   0x6B4D   // #6B6B6B
#define BOX_BLUE      0x0C3F   // #0A84FF  Bluetooth / searching
#define BOX_RED       0xF9C6   // #FF3B30  error
#define BOX_GREEN     0x3EF0   // #3DDC84  connected (Figma; the app's night green)
#define BOX_ORANGE    0xFC60   // #FF8C00  updating (owner, 2026-12-09: its own screen, "flashing orange")

static bool screenDay = false;  // false = night (default)

enum BoardScreen : uint8_t { BOARD_SCREEN_NONE, BOARD_SCREEN_BOOT, BOARD_SCREEN_WAITING, BOARD_SCREEN_READY,
                             BOARD_SCREEN_PAIRING, BOARD_SCREEN_UPDATING };
static BoardScreen boardScreen = BOARD_SCREEN_NONE;  // the board screen last drawn (redrawn on a theme change)

static inline uint16_t boxBg() { return screenDay ? BOX_DAY_BG : BOX_NIGHT_BG; }
static inline uint16_t boxFg() { return screenDay ? BOX_DAY_FG : BOX_NIGHT_FG; }
static inline uint16_t boxSub() { return screenDay ? BOX_DAY_SUB : BOX_NIGHT_SUB; }

static void loadScreenTheme() {
    Preferences prefs;
    if (prefs.begin("screen", true)) {
        screenDay = prefs.getUChar("day", 0) == 1;
        prefs.end();
    }
}

static const BoxGlyph* boxGlyph(const BoxFont& f, char c) {
    uint8_t code = (uint8_t)c;
    if (code < f.first || code > f.last) code = '?';
    return &f.glyphs[code - f.first];
}

// Width of `text` in px (advances are in quarter pixels).
static int16_t boxTextWidth(const BoxFont& f, const char* text) {
    int32_t q = 0;
    for (const char* c = text; *c; c++) q += boxGlyph(f, *c)->advQ;
    return (int16_t)((q + 2) / 4);
}

static inline uint16_t box565Blend(uint16_t bg, uint16_t fg, uint8_t a /* 0..15 */) {
    const int32_t br = bg >> 11, bgG = (bg >> 5) & 0x3F, bb = bg & 0x1F;
    const int32_t fr = fg >> 11, fgG = (fg >> 5) & 0x3F, fb = fg & 0x1F;
    const int32_t r = br + (fr - br) * a / 15, g = bgG + (fgG - bgG) * a / 15, b = bb + (fb - bb) * a / 15;
    return (uint16_t)((r << 11) | (g << 5) | b);
}

// One line of text, its box's top edge at `top` (as Figma places it), left edge at `x`. The whole line is
// composed into one buffer over the solid background `bg` and sent in one write, so it never flickers and
// overlapping glyph boxes can't erase each other.
static void boxDrawText(const BoxFont& f, const char* text, int16_t x, int16_t top, uint16_t fg, uint16_t bg, int16_t scale = 1) {
    const int16_t w = boxTextWidth(f, text) + 4;  // + a little for glyphs that overhang their advance
    const int16_t h = f.ascent + f.descent;
    if (w <= 4 || h <= 0) return;
    uint8_t* cov = (uint8_t*)calloc((size_t)w * h, 1);
    uint16_t* px = (uint16_t*)malloc((size_t)w * h * 2);
    if (!cov || !px) { free(cov); free(px); return; }
    int32_t penQ = 0;
    for (const char* c = text; *c; c++) {
        const BoxGlyph* g = boxGlyph(f, *c);
        const int16_t gx = (int16_t)((penQ + 2) / 4) + g->x;
        const int16_t gy = f.ascent + g->y;
        for (int16_t yy = 0; yy < g->h; yy++) {
            for (int16_t xx = 0; xx < g->w; xx++) {
                const int16_t X = gx + xx, Y = gy + yy;
                if (X < 0 || Y < 0 || X >= w || Y >= h) continue;
                const uint32_t i = (uint32_t)yy * g->w + xx;
                const uint8_t byte = pgm_read_byte(&f.bits[g->offset + i / 2]);
                const uint8_t a = (i & 1) ? (byte & 0x0F) : (byte >> 4);
                uint8_t& dst = cov[Y * w + X];
                if (a > dst) dst = a;
            }
        }
        penQ += g->advQ;
    }
    if (scale <= 1) {
        for (int32_t i = 0; i < (int32_t)w * h; i++) px[i] = box565Blend(bg, fg, cov[i]);
        boxBlit(x, top, px, w, h);
    } else {  // whole-number enlargement (pairing screen): each pixel becomes scale x scale
        const int16_t W = w * scale, H = h * scale;
        uint16_t* big = (uint16_t*)malloc((size_t)W * H * 2);
        if (big) {
            for (int16_t Y = 0; Y < H; Y++)
                for (int16_t X = 0; X < W; X++) big[(int32_t)Y * W + X] = box565Blend(bg, fg, cov[(Y / scale) * w + X / scale]);
            boxBlit(x, top, big, W, H);
            free(big);
        }
    }
    free(cov);
    free(px);
}

static void boxTextCentred(const BoxFont& f, const char* text, int16_t top, uint16_t fg, int16_t scale = 1) {
    boxDrawText(f, text, (DISPLAY_WIDTH - boxTextWidth(f, text) * scale) / 2, top, fg, boxBg(), scale);
}

// Hollow square of side `side` and stroke `stroke`, hard corners.
static void boxOutline(int16_t x, int16_t y, int16_t side, int16_t stroke, uint16_t color) {
    boxFillRect(x, y, side, stroke, color);
    boxFillRect(x, y + side - stroke, side, stroke, color);
    boxFillRect(x, y, stroke, side, color);
    boxFillRect(x + side - stroke, y, stroke, side, color);
}

// The logo mark (Figma, same as the app's): a hollow square, ~9 % stroke, and a small square (~24 %) low and
// to the right inside it. Its top-left and side for a mark of side `side` at (x, y).
static inline int16_t boxLogoStroke(int16_t side) { return (side * 9 + 50) / 100; }
static void boxLogoInner(int16_t x, int16_t y, int16_t side, int16_t* ix, int16_t* iy, int16_t* is) {
    *is = (side * 24 + 50) / 100;
    const int16_t at = (side * 545 + 500) / 1000;
    *ix = x + at;
    *iy = y + at;
}

// The inner square is `innerColor`: blue while searching, green once connected, the ink colour at boot.
static void boxLogoMark(int16_t x, int16_t y, int16_t side, uint16_t ink, uint16_t innerColor) {
    int16_t ix, iy, is;
    boxLogoInner(x, y, side, &ix, &iy, &is);
    boxOutline(x, y, side, boxLogoStroke(side), ink);
    boxFillRect(ix, iy, is, is, innerColor);
}

// Figma frames 2, 3 and 5 at 240 x 240, enlarged (owner, 2026-12-05: "the text and logo need to be larger"):
// a 60 px mark at y 46, the title's box at y 122, the grey mono line's at y 168, all centred.
#define STATUS_MARK_SIDE 60
#define STATUS_MARK_Y    46
#define STATUS_TITLE_Y   122
#define STATUS_SUB_Y     168

// Logo (or the red "!" square when `error`), a title and a grey mono line ('\x7F' = the middle dot).
static void boxStatusScreen(const char* title, const char* sub, uint16_t inner, bool error) {
    songTextForget();
    panelShowsImage = false;
    boxFillScreen(boxBg());
    if (error) {
        const int16_t side = STATUS_MARK_SIDE, x = (DISPLAY_WIDTH - side) / 2, y = STATUS_MARK_Y;
        boxOutline(x, y, side, 5, BOX_RED);
        boxFillRect(x + side / 2 - 3, y + 13, 6, 22, BOX_RED);  // "!" bar
        boxFillRect(x + side / 2 - 3, y + 40, 6, 6, BOX_RED);   // "!" dot
    } else {
        boxLogoMark((DISPLAY_WIDTH - STATUS_MARK_SIDE) / 2, STATUS_MARK_Y, STATUS_MARK_SIDE, boxFg(), inner);
    }
    boxTextCentred(BoxFontTitle, title, STATUS_TITLE_Y, boxFg());
    boxTextCentred(BoxFontMono, sub, STATUS_SUB_Y, boxSub());
}

// Power-on (Figma frame 1): a 54 px mark at y 76 and "the box" at y 145.
#define BOOT_LOGO_SIDE 54
#define BOOT_LOGO_Y    76
#define BOOT_WORD_Y    145

void showBootScreen() {
    panelShowsImage = false;
    boardScreen = BOARD_SCREEN_BOOT;
    boxFillScreen(boxBg());
    boxLogoMark((DISPLAY_WIDTH - BOOT_LOGO_SIDE) / 2, BOOT_LOGO_Y, BOOT_LOGO_SIDE, boxFg(), boxFg());
    boxTextCentred(BoxFontWordmark, "the box", BOOT_WORD_Y, boxFg());
}


// Searching flash (owner, 2026-12-04): the status LED and the waiting screen's logo square go on and off
// together, half a period each.
#define SEARCH_FLASH_MS 1000
static unsigned long searchFlashStart = 0;  // set when the waiting screen is drawn: its square starts "on"
static int8_t searchFlashShown = -1;        // what the square shows now: 1 blue, 0 background, -1 unknown
static bool searchFlashOn(unsigned long now) {
    return ((now - searchFlashStart) % SEARCH_FLASH_MS) < SEARCH_FLASH_MS / 2;
}

// Same layout as boxStatusScreen(): repaint only the logo's inner square.
static void waitingScreenSquares(uint16_t color) {
    int16_t ix, iy, is;
    boxLogoInner((DISPLAY_WIDTH - STATUS_MARK_SIDE) / 2, STATUS_MARK_Y, STATUS_MARK_SIDE, &ix, &iy, &is);
    // Resync the panel's window first (a 1x1 write on a background pixel, as fillScreenResynced does):
    // this small fill repeats every half second with the same window, which Arduino_ST7789 caches, so one
    // garbled window command used to make the flash draw as a stray blue line (owner, 2026-12-05).
    gfx->drawPixel(0, 0, boxBg());
    gfx->fillRect(ix, iy, is, is, color);
}

// Called from loop(): flashes the square while the waiting screen is up (only on a change of phase).
static void waitingScreenFlashStep() {
    if (boardScreen != BOARD_SCREEN_WAITING || panelShowsImage) { searchFlashShown = -1; return; }
    const bool on = searchFlashOn(millis());
    if (searchFlashShown == (on ? 1 : 0)) return;
    searchFlashShown = on ? 1 : 0;
    waitingScreenSquares(on ? BOX_BLUE : boxBg());
}

// Not connected: waiting for the phone (Figma frame 2).
void showWaitingScreen() {
    boardScreen = BOARD_SCREEN_WAITING;
    boxStatusScreen("open the app", "BLUETOOTH \x7F SEARCHING", BOX_BLUE, false);
    // The square was just drawn blue: the flash (and the LED's, which reads the same clock) starts "on".
    searchFlashStart = millis();
    searchFlashShown = 1;
}

// Firmware update (BLE 1.39) coming in: its own screen (owner, 2026-12-09: "make a custom loading screen
// instead of reusing the bluetooth ... flashing orange"). The logo's square flashes orange on the search flash's
// clock and the percentage received shows under the words.
#define UPDATE_PCT_Y 200
static int updateShownPct = -1;
void showUpdatingScreen() {
    boxStatusScreen("updating", "KEEP IT PLUGGED IN", BOX_ORANGE, false);
    boardScreen = BOARD_SCREEN_UPDATING;
    searchFlashStart = millis();
    searchFlashShown = 1;
    updateShownPct = -1;
}

// From loop() while the update screen is up: flash the square, and show the percentage when it changes.
static void updatingScreenStep(uint32_t got, uint32_t size) {
    if (boardScreen != BOARD_SCREEN_UPDATING || panelShowsImage) return;
    const bool on = searchFlashOn(millis());
    if (searchFlashShown != (on ? 1 : 0)) {
        searchFlashShown = on ? 1 : 0;
        waitingScreenSquares(on ? BOX_ORANGE : boxBg());
    }
    const int pct = size ? (int)((uint64_t)got * 100 / size) : 0;
    if (pct != updateShownPct) {
        updateShownPct = pct;
        char line[8];
        snprintf(line, sizeof(line), "%d%%", pct);
        gfx->drawPixel(0, 0, boxBg());  // panel-window resync, as waitingScreenSquares
        boxFillRect(0, UPDATE_PCT_Y - 4, DISPLAY_WIDTH, 30, boxBg());
        boxTextCentred(BoxFontMono, line, UPDATE_PCT_Y, boxSub());
    }
}

// Connected, nothing played yet (Figma frame 3).
void showReadyScreen() {
    boardScreen = BOARD_SCREEN_READY;
    boxStatusScreen("play something", "CONNECTED \x7F ON SPOTIFY", BOX_GREEN, false);
}

// Fatal: no usable SD card (Figma frame 5; setup() halts after this).
void showNoCardScreen() {
    boardScreen = BOARD_SCREEN_NONE;
    boxStatusScreen("no memory card", "INSERT CARD \x7F RESTART", BOX_RED, true);
}

// 1.39: the code to type into the iPhone's pairing popup.
static void showPairingScreen() {
    animActive = false;
    char code[8];
    snprintf(code, sizeof(code), "%03u %03u", (unsigned)(pairCode / 1000), (unsigned)(pairCode % 1000));
    songTextForget();
    panelShowsImage = false;
    boxFillScreen(boxBg());
    boxTextCentred(BoxFontTitle, code, 40, BOX_BLUE, 2);               // the code, twice the size
    boxTextCentred(BoxFontMono, "TYPE IT ON", 130, boxSub(), 2);       // caption on two lines so it can be 2x
    boxTextCentred(BoxFontMono, "YOUR PHONE", 168, boxSub(), 2);
    boardScreen = BOARD_SCREEN_PAIRING;
}

static void redrawBoardScreen() {
    switch (boardScreen) {
        case BOARD_SCREEN_PAIRING: showPairingScreen(); break;
        case BOARD_SCREEN_BOOT: showBootScreen(); break;
        case BOARD_SCREEN_WAITING: showWaitingScreen(); break;
        case BOARD_SCREEN_READY: showReadyScreen(); break;
        case BOARD_SCREEN_UPDATING: showUpdatingScreen(); break;
        default: break;
    }
}

// Draws the screen the board shows now (boot logo or "play something") into `buf` instead of the panel,
// leaving the board's state as it was. False when no such screen is up (then the caller uses black).
static bool renderBoardScreenTo(uint16_t* buf) {
    if (!buf || (boardScreen != BOARD_SCREEN_BOOT && boardScreen != BOARD_SCREEN_READY)) return false;
    const bool shows = panelShowsImage;
    const BoardScreen was = boardScreen;
    boxCanvas = buf;
    if (was == BOARD_SCREEN_BOOT) showBootScreen(); else showReadyScreen();
    boxCanvas = nullptr;
    boardScreen = was;
    panelShowsImage = shows;
    return true;
}

void resetToWaitingScreen() {
    animActive = false;  // 1.25: a disconnect ends a GIF (the app sends it again if wanted)
    panelShowsImage = false;
    showingStartupScreen = true;
    showWaitingScreen();
}

static void bootRainbow();    // power-on intro, defined with the status LED code below
static void bootToWaiting();  // intro -> waiting screen move, same place

// ==================================================
// BLUETOOTH LE SETUP FUNCTION
// ==================================================

void setupBLE() {
    Serial.println("\n========================================");
    Serial.println("Bluetooth LE Initialization");
    Serial.println("========================================");

    // Initialize BLE device
    NimBLEDevice::init("Spotify Display");
    Serial.println("BLE Device initialized: 'Spotify Display' (NimBLE)");
    // Prefer LE 2M for every connection; onConnect also asks per connection. PHY, data length and
    // interval changes are reported through the GAP handler (host task: only copies values, loop() logs them).
    NimBLEDevice::setDefaultPhy(BLE_GAP_LE_PHY_2M_MASK, BLE_GAP_LE_PHY_2M_MASK);
    NimBLEDevice::setCustomGapHandler(onGapEvent);
    // Request maximum MTU for faster data transfer (512 byte payload vs 20 byte default)
    NimBLEDevice::setMTU(517);  // 512 payload + 5 header bytes
    // BLE_PROTOCOL 1.39: bonded, encrypted, with a code this screen shows (LE Secure Connections).
    NimBLEDevice::setSecurityAuth(true, true, true);
    // Audit 2026-12-11: refuse legacy pairing. Its 6-digit key can be brute-forced from a sniffed pairing, and an
    // attacker in the middle could strip the Secure Connections bit. Every iPhone since iOS 8 pairs with SC.
    ble_hs_cfg.sm_sc_only = 1;
    NimBLEDevice::setSecurityIOCap(BLE_HS_IO_DISPLAY_ONLY);
    NimBLEDevice::setSecurityInitKey(BLE_SM_PAIR_KEY_DIST_ENC | BLE_SM_PAIR_KEY_DIST_ID);
    NimBLEDevice::setSecurityRespKey(BLE_SM_PAIR_KEY_DIST_ENC | BLE_SM_PAIR_KEY_DIST_ID);
    {
        Preferences prefs;
        if (prefs.begin("pair", true)) {
            prefs.getString("owner", ownerId, sizeof(ownerId));
            prefs.end();
        }
        Serial.println(ownerId[0] ? "BLE: locked to its owner's phone" : "BLE: no owner yet, the first phone to pair is it");
    }
    // BLE_PROTOCOL 1.30: image transfers over an L2CAP channel (the app opens it after `CAPS:l2cap:<psm>`).
    l2Rec.reserve(L2CAP_REC_MAX);
    NimBLEDevice::createL2CAPServer()->createService(L2CAP_PSM, L2CAP_SDU_MTU, &l2capCallbacks);
    Serial.printf("BLE: L2CAP images on PSM 0x%04x\n", (unsigned)L2CAP_PSM);

    // Create BLE server
    pServer = NimBLEDevice::createServer();
    pServer->setCallbacks(new MyServerCallbacks());
    // NimBLE restarts advertising itself after a disconnect, as Bluedroid did. With that off (first NimBLE
    // build) a phone that connected and dropped before loop() noticed left the board invisible for good
    // (2026-12-04). loop()'s own restart below is then a harmless repeat.
    pServer->advertiseOnDisconnect(true);
    Serial.println("BLE Server created");

    // Create BLE service. NimBLE sizes the attribute table itself and adds the notify descriptor (CCCD)
    // to every NOTIFY characteristic, so there is no handle count and no BLE2902 here.
    NimBLEService *pService = pServer->createService(SERVICE_UUID);
    Serial.println("BLE Service created");

    // Status characteristic (Read, Notify) - Ready signal
    pStatusChar = pService->createCharacteristic(
        STATUS_CHAR_UUID,
        NIMBLE_PROPERTY::READ | NIMBLE_PROPERTY::NOTIFY |
        NIMBLE_PROPERTY::READ_ENC | NIMBLE_PROPERTY::READ_AUTHEN
    );
    Serial.println("  + Status characteristic (ffe1)");

    // Cache check characteristic (Write, Notify) - Cache validation
    pCacheChar = pService->createCharacteristic(
        CACHE_CHAR_UUID,
        NIMBLE_PROPERTY::WRITE | NIMBLE_PROPERTY::NOTIFY |
        NIMBLE_PROPERTY::WRITE_ENC | NIMBLE_PROPERTY::WRITE_AUTHEN
    );
    pCacheChar->setCallbacks(new CacheCheckCallbacks());
    Serial.println("  + Cache check characteristic (ffe2)");

    // Image transfer characteristic (Write + Write Without Response, Notify)
    // WRITE_NR lets iOS use the fast write path (no per-chunk ACK)
    pImageChar = pService->createCharacteristic(
        IMAGE_CHAR_UUID,
        NIMBLE_PROPERTY::WRITE |
        NIMBLE_PROPERTY::WRITE_NR |
        NIMBLE_PROPERTY::NOTIFY |
        NIMBLE_PROPERTY::WRITE_ENC | NIMBLE_PROPERTY::WRITE_AUTHEN
    );
    pImageChar->setCallbacks(new ImageTransferCallbacks());
    Serial.println("  + Image transfer characteristic (ffe3)");

    // Status messages characteristic (Notify) - Error/success messages
    pMsgChar = pService->createCharacteristic(
        MESSAGE_CHAR_UUID,
        NIMBLE_PROPERTY::NOTIFY
    );
    Serial.println("  + Messages characteristic (ffe4)");

    // Brightness characteristic (Write) - backlight PWM level 0..255
    pBrightnessChar = pService->createCharacteristic(
        BRIGHTNESS_CHAR_UUID,
        NIMBLE_PROPERTY::WRITE | NIMBLE_PROPERTY::WRITE_ENC | NIMBLE_PROPERTY::WRITE_AUTHEN
    );
    pBrightnessChar->setCallbacks(new BrightnessCallbacks());
    Serial.println("  + Brightness characteristic (ffe5)");

    // Status LED brightness (Write) - 0..255 of the LED's safe cap (BLE_PROTOCOL 1.13)
    NimBLECharacteristic* pLedChar = pService->createCharacteristic(
        STATUS_LED_CHAR_UUID,
        NIMBLE_PROPERTY::WRITE | NIMBLE_PROPERTY::WRITE_ENC | NIMBLE_PROPERTY::WRITE_AUTHEN
    );
    pLedChar->setCallbacks(new StatusLedCallbacks());
    Serial.println("  + Status LED characteristic (ffe6)");

    // Box management (Write): firmware update and forget (BLE_PROTOCOL 1.39). 1.40: also Write Without Response,
    // so the update's pieces need no reply each (owner, 2026-12-09: "make the box update faster"); every piece is
    // still checked for its offset, and the whole image by MD5 before it is written.
    NimBLECharacteristic* pBoxChar = pService->createCharacteristic(
        BOX_CHAR_UUID,
        NIMBLE_PROPERTY::WRITE | NIMBLE_PROPERTY::WRITE_NR | NIMBLE_PROPERTY::WRITE_ENC | NIMBLE_PROPERTY::WRITE_AUTHEN
    );
    pBoxChar->setCallbacks(new BoxCallbacks());
    Serial.println("  + Box characteristic (ffe7)");

    // Start the service
    pService->start();
    Serial.println("BLE Service started");

    // Advertising, laid out as Bluedroid did: service UUID (and preferred interval) in the advert, the
    // name in the scan response (the app finds the board by name).
    NimBLEAdvertising *pAdvertising = NimBLEDevice::getAdvertising();
    pAdvertising->addServiceUUID(SERVICE_UUID);
    pAdvertising->enableScanResponse(true);
    pAdvertising->setName("Spotify Display");
    pAdvertising->setPreferredParams(0x06, 0x12);  // iPhone connection optimization

    NimBLEDevice::startAdvertising();
    Serial.printf("BLE address: %s\n", NimBLEDevice::getAddress().toString().c_str());

    Serial.println("\n✓ BLE Server ready!");
    Serial.println("✓ Advertising as 'Spotify Display'");
    Serial.println("========================================\n");
}

static void bootCrashCheck() {
  const esp_reset_reason_t r = esp_reset_reason();
  Preferences prefs;
  if (!prefs.begin("boot", false)) return;
  if (r == ESP_RST_PANIC || r == ESP_RST_INT_WDT || r == ESP_RST_TASK_WDT || r == ESP_RST_WDT) {
    bootCrashes = prefs.getUChar("n", 0) + 1;
    prefs.putUChar("n", bootCrashes);
    if (bootCrashes >= 3) {  // a bad update: boot the previous firmware
      prefs.putUChar("n", 0);
      prefs.end();
      const esp_partition_t* other = esp_ota_get_next_update_partition(nullptr);
      if (other && esp_ota_set_boot_partition(other) == ESP_OK) ESP.restart();
      return;
    }
  } else if (prefs.getUChar("n", 0)) {
    bootCrashes = prefs.getUChar("n", 0);  // a clean reset does not count, but the count stays until 30 s are up
  }
  prefs.end();
}

void setup() {
  bootCrashCheck();
  loopTaskHandle = xTaskGetCurrentTaskHandle();  // setup() and loop() share Arduino's loop task
  // Initialize SD card (REQUIRED for caching)
  pinMode(SD_CS, OUTPUT);

  // CRITICAL: Set RX buffer size BEFORE Serial.begin()
  Serial.setRxBufferSize(16384);  // 16KB buffer for fast reception at 921600 baud
  Serial.begin(921600);
  Serial.setTimeout(3000);  // 3 second timeout (115KB @ 921600 baud ≈ 2.5s + safety margin)
  // No startup wait for the serial monitor: it cost a full second of boot every power-on.

  // PSRAM Initialization and check
  Serial.println("\n========================================");
  Serial.println("PSRAM Initialization");
  Serial.println("========================================");
  if (psramFound()) {
    Serial.printf("PSRAM found: %d bytes (%.2f MB)\n", ESP.getPsramSize(), ESP.getPsramSize() / 1024.0 / 1024.0);
    Serial.printf("Free PSRAM: %d bytes (%.2f MB)\n", ESP.getFreePsram(), ESP.getFreePsram() / 1024.0 / 1024.0);
  } else {
    Serial.println("WARNING: PSRAM NOT FOUND!");
    Serial.println("BLE operations may crash due to insufficient memory.");
  }
  Serial.println("========================================\n");

  // FIXED: Initialize backlight BEFORE display (prevents white screen)
  pinMode(TFT_BL, OUTPUT);
  ledcSetup(TFT_BL_PWM_CHANNEL, 5000, 8);   // 5kHz, 8-bit duty (0-255)
  ledcAttachPin(TFT_BL, TFT_BL_PWM_CHANNEL);
  // Backlight OFF until the panel has been cleared: panel RAM powers up with random pixels, and
  // with the light on they show for the ~0.3 s of reset + init below. (Driving the pin also stops
  // it floating high, which is what the old "white screen" fix was for.)
  ledcWrite(TFT_BL_PWM_CHANNEL, 0);

  // Hardware reset sequence
  pinMode(TFT_RST, OUTPUT);
  digitalWrite(TFT_RST, HIGH);
  delay(10);
  digitalWrite(TFT_RST, LOW);
  delay(20);
  digitalWrite(TFT_RST, HIGH);
  delay(150);

  // Initialize Arduino_GFX display
  gfx->begin();
  loadScreenTheme();  // 1.33 day / night, before the first fill
  // Clear the random power-up contents, then turn the light on (low during the ~1 s of SD init).
  gfx->fillScreen(boxBg());
  ledcWrite(TFT_BL_PWM_CHANNEL, 50);
  neopixelWrite(STATUS_LED_PIN, 0, 0, 0);  // status LED starts dark (it can latch junk at power-up)
  {
    // 1.19: light style and loading colour from the last app write, so the power-on light follows it.
    Preferences prefs;
    if (prefs.begin("lights", true)) {
      const uint8_t style = prefs.getUChar("style", LED_STYLE_CONSUMER);
      const uint8_t colour = prefs.getUChar("colour", 0);
      ledStyle = style == LED_STYLE_DEVELOPER ? LED_STYLE_DEVELOPER : LED_STYLE_CONSUMER;
      ledLoadColour = colour < LED_LOAD_COLOURS ? colour : 0;
      prefs.end();
    }
  }

  // Configure MADCTL register (0x36) for RGB/BGR color order
  // Using 0x00: RGB mode (matches RGB565 format from Python)
  bus->beginWrite();
  bus->writeCommand(0x36); // MADCTL
  bus->write(0x00);        // Binary: 00000000 - RGB mode
  bus->endWrite();

  // ST7789 gamma: the datasheet's typical gamma 2.2 (sRGB) curve, so covers show in native colour
  // (owner's choice 2026-11-22; the app's colour boost is off too). Values from
  // resources/st7789vw_gamma_reference.md "Default γ=2.2". The earlier "punchy" table, to go back:
  //   pos {0xD0,0x06,0x10,0x14,0x16,0x30,0x3F,0x55,0x4A,0x16,0x0C,0x0A,0x1E,0x22}
  //   neg {0xD0,0x05,0x0F,0x13,0x16,0x30,0x3E,0x47,0x53,0x30,0x20,0x20,0x21,0x24}
  const uint8_t gammaPos[] = {0xD0,0x04,0x0D,0x11,0x13,0x2B,0x3F,0x54,0x4C,0x18,0x0D,0x0B,0x1F,0x23};
  const uint8_t gammaNeg[] = {0xD0,0x04,0x0C,0x11,0x13,0x2C,0x3F,0x44,0x51,0x2F,0x1F,0x1F,0x20,0x23};
  bus->beginWrite();
  bus->writeCommand(0xE0);
  for (size_t i = 0; i < sizeof(gammaPos); i++) bus->write(gammaPos[i]);
  bus->writeCommand(0xE1);
  for (size_t i = 0; i < sizeof(gammaNeg); i++) bus->write(gammaNeg[i]);
  bus->endWrite();

  // Increase backlight to normal brightness after init complete
  ledcWrite(TFT_BL_PWM_CHANNEL, brightness);

  // Initialize SD card for caching
  // Try default SPI first, then FSPI, then HSPI
  bool sdInitialized = false;

  Serial.println("\n========================================");
  Serial.println("ESP32-S3 SD Card Initialization");
  Serial.println("========================================");

  // SD card uses dedicated SPI bus (not shared with display)
  Serial.println("Initializing SD card on dedicated SPI bus:");
  Serial.println("  CLK: 21, MISO: 16, MOSI: 18, CS: 17");

  // Try 1: High speed (25MHz - SD card spec maximum)
  Serial.println("\n1. Testing @ 25MHz...");
  SPI.begin(SD_CLK, SD_MISO, SD_MOSI, SD_CS);
  if (SD.begin(SD_CS, SPI, 25000000)) {
    sdInitialized = true;
    Serial.println("   ✓ SUCCESS @ 25MHz!\n");
    printCardInfo();
  }
  // Try 2: Medium speed for compatibility (if 25MHz fails)
  else {
    Serial.println("   ✗ FAILED @ 25MHz\n");
    Serial.println("2. Testing @ 10MHz (compatibility mode)...");
    SPI.end();
    SPI.begin(SD_CLK, SD_MISO, SD_MOSI, SD_CS);
    if (SD.begin(SD_CS, SPI, 10000000)) {
      sdInitialized = true;
      Serial.println("   ✓ SUCCESS @ 10MHz (card is slower)\n");
      printCardInfo();
    } else {
      Serial.println("   ✗ FAILED @ 10MHz\n");
    }
  }

  if (!sdInitialized) {
    showTroubleshooting();
    Serial.println("SD card initialization failed: running without the cache");
    Serial.flush();
    // Audit 2026-12-11: this used to halt for good, so Bluetooth never started and not even an app update could
    // reach the box. Now it says so for a few seconds and runs without a cache: every cover is a miss and is sent
    // whole, saves fail quietly (SD calls on an unmounted card return errors), and a card needs a restart.
    showNoCardScreen();
    delay(4000);
  }

  // Create cache directory if it doesn't exist
  Serial.println("Creating /cache directory...");
  if (!SD.exists("/cache")) {
    if (SD.mkdir("/cache")) {
      Serial.println("✓ Cache directory created\n");
    } else {
      Serial.println("✗ Failed to create cache directory\n");
    }
  } else {
    Serial.println("✓ Cache directory exists\n");
  }

  buildCacheIndex();

  Serial.println("========================================");
  Serial.println("SD CARD READY FOR CACHING");
  Serial.println("========================================\n");
  Serial.flush();

  // Pre-allocate image buffer ONCE from PSRAM to prevent heap fragmentation
  if (psramFound()) {
    imageBuffer = (uint16_t*)ps_malloc(IMAGE_SIZE);  // Allocate from PSRAM
    Serial.println("Allocating image buffer from PSRAM...");
  } else {
    imageBuffer = (uint16_t*)malloc(IMAGE_SIZE);  // Fallback to regular heap
    Serial.println("WARNING: Allocating image buffer from heap (no PSRAM)");
  }

  rxBuffer = psramFound() ? (uint16_t*)ps_malloc(IMAGE_SIZE) : (uint16_t*)malloc(IMAGE_SIZE);
  // 1.36: the title / artist band (57 KB); without it the board never says CAPS:songtext.
  songTextPx = psramFound() ? (uint16_t*)ps_malloc(DISPLAY_WIDTH * SONG_TEXT_MAX_ROWS * 2) : nullptr;
  // 1.37: words overlay buffers (2 x 7200 mask bytes, 2 composed layers + 1 fade frame of 115,200 B each);
  // without all of them the board never says CAPS:songtext2.
  if (psramFound()) {
    st2RxMask = (uint8_t*)ps_malloc(ST2_MAX_BYTES);
    st2HeldMask = (uint8_t*)ps_malloc(ST2_MAX_BYTES);
    st2Buf[0] = (uint16_t*)ps_malloc(IMAGE_SIZE);
    st2Buf[1] = (uint16_t*)ps_malloc(IMAGE_SIZE);
    st2Frame = (uint16_t*)ps_malloc(IMAGE_SIZE);
    st2Full = (uint16_t*)ps_malloc(IMAGE_SIZE);
    tmMask = (uint8_t*)ps_malloc(ST2_MAX_BYTES);
    st2Ready = st2RxMask && st2HeldMask && tmMask && st2Buf[0] && st2Buf[1] && st2Frame && st2Full;
    Serial.printf("Song text 1.37 buffers: %s\n", st2Ready ? "ok" : "not allocated");
  }
  // Frame-composed transitions only; without them those transitions fall back to Wipe Up.
  if (psramFound()) {
    prevBuffer = (uint16_t*)ps_malloc(IMAGE_SIZE);
    composeBuffer = (uint16_t*)ps_malloc(IMAGE_SIZE);
  }
  Serial.printf("Compose buffers: %s\n", (prevBuffer && composeBuffer) ? "ok" : "MISSING (frame transitions disabled)");
  // Compressed transfers (1.11). Without these the board simply never advertises CAPS:deflate.
  if (psramFound()) {
    rxPacked = (uint8_t*)ps_malloc(IMAGE_SIZE);
    inflator = (tinfl_decompressor*)ps_malloc(sizeof(tinfl_decompressor));
  }
  Serial.printf("Deflate receive: %s\n", (rxPacked && inflator) ? "ok" : "MISSING (raw frames only)");
  // JPEG covers (1.27): a 172,800-byte RGB888 frame in PSRAM, TJpgDec's 8 KB pool in internal RAM.
  if (psramFound() && rxPacked) {
    jpegRGB = (uint8_t*)ps_malloc(DISPLAY_WIDTH * DISPLAY_HEIGHT * 3);
    jpegWork = (uint8_t*)malloc(JPEG_WORK_BYTES);
    if (!jpegRGB || !jpegWork) {
      free(jpegRGB);
      free(jpegWork);
      jpegRGB = jpegWork = nullptr;
    }
  }
  Serial.printf("JPEG receive: %s\n", jpegRGB ? "ok" : "MISSING (no CAPS:jpeg)");
  // 1.25 animations: two 2 MB PSRAM buffers. Both or neither; without them no CAPS:anim.
  if (psramFound() && rxPacked && inflator) {
    animFrames = (uint8_t*)ps_malloc(ANIM_MAX_RAW);
    // 1.31: room for a 15 s full-size GIF's JPEGs; the old 2 MB if that much isn't free (no CAPS:anim240).
    animPacked = (uint8_t*)ps_malloc(ANIM_MAX_PACKED);
    animPackedCap = animPacked ? ANIM_MAX_PACKED : 0;
    if (!animPacked) {
      animPacked = (uint8_t*)ps_malloc(ANIM_MAX_RAW);
      animPackedCap = animPacked ? ANIM_MAX_RAW : 0;
    }
    if (!animFrames || !animPacked) {
      free(animFrames);
      free(animPacked);
      animFrames = animPacked = nullptr;
    }
  }
  Serial.printf("Animation buffers: %s, %u KB for GIF JPEGs (PSRAM free %u)\n",
                animFrames ? "ok" : "MISSING (no GIFs)", (unsigned)(animPackedCap / 1024), (unsigned)ESP.getFreePsram());

  if (!imageBuffer || !rxBuffer) {
    Serial.println("FATAL: Cannot allocate image buffers");
    Serial.flush();
    while(1) delay(1000); // Halt system - cannot continue without buffer
  }
  Serial.printf("Image buffers allocated: 2 x %d bytes (free heap: %d)\n", IMAGE_SIZE, ESP.getFreeHeap());
  Serial.flush();

  // Start BLE first so the phone can find the board while the greeting plays.
  setupBLE();

  // Boot: "the box" logo and wordmark; the logo's inner square and the status LED sweep one rainbow
  // together, as the app's launch intro does (INTRO_RAINBOW_MS + INTRO_SETTLE_MS, owner 2026-12-06).
  showBootScreen();
  bootRainbow();

  // If the phone already connected during the boot screen, the logo stays up while it sends its cover
  // (loop() draws "play something" only if nothing comes); otherwise show the waiting screen. Owner,
  // 2026-12-06: never show "searching" when already connected.
  if (!deviceConnected) bootToWaiting();


  Serial.println("SETUP COMPLETE - BLE MODE ACTIVE.");
  Serial.flush();
}

// Type `bench` in the serial monitor (921600): every transition is drawn once on the panel at speed 1 with a fixed
// seed, from the cover on screen to its colour negative, and timed. One line each:
//   TXB <index> <name> total=<ms> worstStep=<ms> waits=<ms> work=<ms>
// `work` = total - waits = drawing and maths. A frame-composed step can't go below ~23 ms (one 115,200-byte
// frame at 40 MHz). Ignores the app meanwhile; the cover is put back at the end.
static void txBenchRun() {
  uint16_t* target = (uint16_t*)ps_malloc(IMAGE_SIZE);
  uint16_t* oldF = (uint16_t*)ps_malloc(IMAGE_SIZE);
  if (!target || !oldF || !composeBuffer) {
    Serial.println("TXB: not enough PSRAM");
    free(target);
    free(oldF);
    return;
  }
  for (int i = 0; i < DISPLAY_WIDTH * DISPLAY_HEIGHT; i++) target[i] = (uint16_t)~imageBuffer[i];
  memcpy(oldF, imageBuffer, IMAGE_SIZE);
  tx_set_speed(1.0f);
  fwSpeed = 1.0f;
  fwStretchDrawing = false;
  Serial.println("TXB start: index name total worstStep waits work (ms)");
  uint32_t sum = 0;
  for (int t = 0; t < TRANSITION_COUNT; t++) {
    if (isRetiredTransition((TransitionType)t)) continue;
    gfx->draw16bitRGBBitmap(0, 0, oldF, DISPLAY_WIDTH, DISPLAY_HEIGHT);
    txBenchWorstUs = 0;
    txBenchWaitUs = 0;
    txBenchOn = true;
    const uint32_t t0 = micros();
    fwStepStartUs = t0;
    const int drawn = tx_run(&FW_PANEL, t, oldF, target, composeBuffer, 0xC0FFEEu);
    const uint32_t total = micros() - t0;
    txBenchOn = false;
    sum += total;
    Serial.printf("TXB %d %s total=%lu worstStep=%lu waits=%lu work=%lu%s\n", t, tx_name(t),
                  (unsigned long)(total / 1000), (unsigned long)(txBenchWorstUs / 1000),
                  (unsigned long)(txBenchWaitUs / 1000), (unsigned long)((total - txBenchWaitUs) / 1000),
                  drawn != t ? " (drew another)" : "");
    ledUpdate();
  }
  Serial.printf("TXB done: %lu ms for all\n", (unsigned long)(sum / 1000));
  gfx->draw16bitRGBBitmap(0, 0, imageBuffer, DISPLAY_WIDTH, DISPLAY_HEIGHT);
  if (prevBuffer) memcpy(prevBuffer, imageBuffer, IMAGE_SIZE);  // the next transition starts from the cover again
  free(target);
  free(oldF);
}

static void cacheBenchRun();  // below the RAM covers it times

static void serialCommandStep() {
  static char line[16];
  static uint8_t n = 0;
  while (Serial.available()) {
    const char c = (char)Serial.read();
    if (c == '\n' || c == '\r') {
      line[n] = 0;
      if (n && strcmp(line, "bench") == 0) txBenchRun();
      if (n && strcmp(line, "cachebench") == 0) cacheBenchRun();
      n = 0;
    } else if (n < sizeof(line) - 1) {
      line[n++] = c;
    }
  }
}

void flushSerialInput() {
  while (Serial.available()) {
    Serial.read();
  }
}

String getCacheFileNameVersioned(const uint8_t* cacheKey, uint8_t version) {
  char filename[48];
  sprintf(filename, "/cache/v%u_"
          "%02X%02X%02X%02X%02X%02X%02X%02X"
          "%02X%02X%02X%02X%02X%02X%02X%02X.bin",
          (unsigned)version,
          cacheKey[0], cacheKey[1], cacheKey[2], cacheKey[3],
          cacheKey[4], cacheKey[5], cacheKey[6], cacheKey[7],
          cacheKey[8], cacheKey[9], cacheKey[10], cacheKey[11],
          cacheKey[12], cacheKey[13], cacheKey[14], cacheKey[15]);
  return String(filename);
}

// Since 2026-12-04: /cache/<first byte in hex>/v1_<key>.bin.
static uint8_t cacheShardMade[32];  // a bit per subfolder known to exist; they are made on first save
String getCacheShardFileName(const uint8_t* cacheKey) {
  String flat = getCacheFileNameVersioned(cacheKey, CACHE_KEY_VERSION);  // "/cache/v1_<hex>.bin"
  return String("/cache/") + flat.substring(10, 12) + flat.substring(6);  // "/cache/XY/v1_<hex>.bin"
}

bool parseCacheFilenameToKey(const String& path, uint8_t* outKey, uint8_t* outVersion) {
  String name = path;
  int slash = name.lastIndexOf('/');
  if (slash >= 0) name = name.substring(slash + 1);
  if (!name.endsWith(".bin")) return false;

  uint8_t version = 0;
  String hexPart;
  if (name.startsWith("v")) {
    int underscore = name.indexOf('_');
    if (underscore < 2) return false;
    String ver = name.substring(1, underscore);
    for (size_t i = 0; i < ver.length(); i++) {
      if (!isdigit((unsigned char)ver[i])) return false;
    }
    version = (uint8_t)ver.toInt();
    hexPart = name.substring(underscore + 1, name.length() - 4);
  } else {
    hexPart = name.substring(0, name.length() - 4);
  }
  if (hexPart.length() != 32) return false;
  for (int i = 0; i < 16; i++) {
    char c1 = hexPart[i * 2];
    char c2 = hexPart[i * 2 + 1];
    if (!isxdigit((unsigned char)c1) || !isxdigit((unsigned char)c2)) return false;
    char pair[3] = {c1, c2, '\0'};
    outKey[i] = (uint8_t)strtoul(pair, nullptr, 16);
  }
  *outVersion = version;
  return true;
}

// False once the index couldn't take a file (PSRAM full: no other limit). Only then can a cover be on SD
// without being in the index, so only then does a miss need the slow SD.exists check.
static bool cacheIndexComplete = true;

// The index: every cover key on the card, in a hash set in PSRAM that doubles as it fills, so it has no
// fixed size (was a 4096-entry array in internal RAM). 17 bytes a slot, at most half full: ~3.5 MB at
// 100,000 covers. Keys are MD5s, so four of their bytes are already a good hash.
static uint8_t (*cacheIdxKeys)[16] = nullptr;
static uint8_t* cacheIdxState = nullptr;  // 0 empty, 1 used, 2 removed
static size_t cacheIdxCap = 0;            // a power of two
static size_t cacheIdxRemoved = 0;

static size_t cacheIdxSlot(const uint8_t* key, size_t cap) {
  uint32_t h;
  memcpy(&h, key + 4, 4);
  return h & (cap - 1);
}

// Rebuilds the table at newCap (also drops removed slots). False if PSRAM has no room.
static bool cacheIdxResize(size_t newCap) {
  uint8_t (*keys)[16] = (uint8_t (*)[16])ps_malloc(newCap * 16);
  uint8_t* state = (uint8_t*)ps_malloc(newCap);
  if (!keys || !state) {
    free(keys);
    free(state);
    Serial.printf("WARN: Cache index can't grow to %u slots; lookups past it ask the card\n", (unsigned)newCap);
    return false;
  }
  memset(state, 0, newCap);
  for (size_t i = 0; i < cacheIdxCap; i++) {
    if (cacheIdxState[i] != 1) continue;
    size_t k = cacheIdxSlot(cacheIdxKeys[i], newCap);
    while (state[k]) k = (k + 1) & (newCap - 1);
    memcpy(keys[k], cacheIdxKeys[i], 16);
    state[k] = 1;
  }
  free(cacheIdxKeys);
  free(cacheIdxState);
  cacheIdxKeys = keys;
  cacheIdxState = state;
  cacheIdxCap = newCap;
  cacheIdxRemoved = 0;
  return true;
}

// Subfolders already read into the index (a bit per first key byte). Reading all 256 at boot took 4 s
// (owner's serial log, 2026-12-04: ~16 ms per folder open), so the index fills one folder at a time: a lookup
// reads its own folder first if it hasn't been read, and loop() reads the rest while idle
// (cacheIndexLoadStep). A count for the phone reads them all (cacheIndexLoadAll).
static uint8_t cacheShardLoaded[32];
static unsigned long cacheIndexLoadMs = 0;  // SD time spent reading subfolders

static void cacheEnsureShard(uint8_t b) {
  if (cacheShardLoaded[b >> 3] & (1 << (b & 7))) return;
  cacheShardLoaded[b >> 3] |= 1 << (b & 7);  // first: the inserts below look keys up in this folder
  if (!(cacheShardMade[b >> 3] & (1 << (b & 7)))) return;  // no folder, nothing in it
  const unsigned long t0 = millis();
  char path[12];
  snprintf(path, sizeof(path), "/cache/%02X", b);
  File dir = SD.open(path);
  if (dir && dir.isDirectory()) {
    for (;;) {
      bool isDir = false;
      String name = dir.getNextFileName(&isDir);
      if (name.length() == 0) break;
      if (isDir || !name.endsWith(".bin")) continue;
      uint8_t key[16];
      uint8_t version = 0;
      if (!parseCacheFilenameToKey(name, key, &version) || version != CACHE_KEY_VERSION || key[0] != b) continue;
      if (!cacheIndexInsert(key)) cacheIndexComplete = false;
    }
  }
  if (dir) dir.close();
  cacheIndexLoadMs += millis() - t0;
}

// Reads the next unread subfolder into the index. False once all are read.
bool cacheIndexLoadStep() {
  for (int b = 0; b < 256; b++) {
    if (cacheShardLoaded[b >> 3] & (1 << (b & 7))) continue;
    cacheEnsureShard((uint8_t)b);
    return true;
  }
  return false;
}

void cacheIndexLoadAll() {
  while (cacheIndexLoadStep()) {
  }
}

void clearCacheIndex() {
  if (cacheIdxState) memset(cacheIdxState, 0, cacheIdxCap);
  cacheIdxRemoved = 0;
  cacheEntryCount = 0;
  memset(cacheShardLoaded, 0xFF, sizeof(cacheShardLoaded));  // empty: nothing left to read
}

// The key's slot, or -1.
static long cacheIndexFind(const uint8_t* cacheKey) {
  cacheEnsureShard(cacheKey[0]);
  if (!cacheIdxCap) return -1;
  for (size_t k = cacheIdxSlot(cacheKey, cacheIdxCap);; k = (k + 1) & (cacheIdxCap - 1)) {
    if (cacheIdxState[k] == 0) return -1;
    if (cacheIdxState[k] == 1 && memcmp(cacheIdxKeys[k], cacheKey, 16) == 0) return (long)k;
  }
}

bool cacheIndexContains(const uint8_t* cacheKey) { return cacheIndexFind(cacheKey) >= 0; }

// Adds the key. False only if PSRAM is full.
bool cacheIndexInsert(const uint8_t* cacheKey) {
  if (cacheIndexContains(cacheKey)) return true;
  if ((cacheEntryCount + cacheIdxRemoved + 1) * 2 > cacheIdxCap) {
    size_t cap = cacheIdxCap ? cacheIdxCap : 2048;
    while ((cacheEntryCount + 1) * 2 > cap) cap *= 2;
    if (cap == cacheIdxCap && (cacheEntryCount + 1) * 4 > cap) cap *= 2;  // room to grow, not just compaction
    if (!cacheIdxResize(cap)) return false;
  }
  size_t k = cacheIdxSlot(cacheKey, cacheIdxCap);
  while (cacheIdxState[k] == 1) k = (k + 1) & (cacheIdxCap - 1);
  if (cacheIdxState[k] == 2) cacheIdxRemoved--;
  memcpy(cacheIdxKeys[k], cacheKey, 16);
  cacheIdxState[k] = 1;
  cacheEntryCount++;
  return true;
}

bool cacheIndexRemove(const uint8_t* cacheKey) {
  const long k = cacheIndexFind(cacheKey);
  if (k < 0) return false;
  cacheIdxState[k] = 2;
  cacheIdxRemoved++;
  if (cacheEntryCount > 0) cacheEntryCount--;
  return true;
}

void buildCacheIndex() {
  const unsigned long t0 = millis();
  clearCacheIndex();
  memset(cacheShardLoaded, 0, sizeof(cacheShardLoaded));
  cacheIndexLoadMs = 0;
  cacheIndexComplete = true;
  memset(cacheShardMade, 0, sizeof(cacheShardMade));
  File root = SD.open("/cache");
  if (!root || !root.isDirectory()) {
    if (root) root.close();
    memset(cacheShardLoaded, 0xFF, sizeof(cacheShardLoaded));
    return;
  }
  // Only /cache itself here: which subfolders exist. Their files are read later (cacheEnsureShard).
  // getNextFileName() reads the directory entry without opening each file.
  uint32_t ignored = 0, shards = 0;  // ignored: files and folders from older firmware, never read
  for (;;) {
    bool isDir = false;
    String name = root.getNextFileName(&isDir);
    if (name.length() == 0) break;
    const String leaf = name.substring(name.lastIndexOf('/') + 1);
    if (isDir && leaf.length() == 2 && isxdigit((unsigned char)leaf[0]) && isxdigit((unsigned char)leaf[1])) {
      const uint8_t b = (uint8_t)strtoul(leaf.c_str(), nullptr, 16);
      cacheShardMade[b >> 3] |= 1 << (b & 7);
      shards++;
    } else if (isDir || leaf.endsWith(".bin")) {
      ignored++;
    }
  }
  root.close();
  Serial.printf("Cache: %lu subfolders found (%lums); covers are read from them as needed\n", (unsigned long)shards,
                millis() - t0);
  if (ignored) Serial.printf("Cache: %lu old files/folders outside the subfolders are ignored; Clear cache deletes them\n",
                             (unsigned long)ignored);
}

bool removeCacheFileAndIndex(const String& filename, const uint8_t* cacheKey) {
  bool removed = SD.remove(filename);
  if (removed && cacheKey) {
    cacheIndexRemove(cacheKey);
    cacheRecoveries++;
  }
  return removed;
}

// Check if image exists in cache index; fallback to SD.exists only if the index is full. With ~320 files in
// /cache each SD.exists searched the whole folder (~330 ms), so every new song's miss took 665 ms
// (owner's serial log, 2026-12-04). The index is built from the folder at boot and updated on every save
// and removal, so while it is complete a miss is a miss.
static int ramcFind(const uint8_t* key);
bool isCached(uint8_t* cacheKey) {
  if (cacheIndexContains(cacheKey)) return true;
  if (ramcFind(cacheKey) >= 0) return true;  // kept in RAM (works with no card too)
  if (cacheIndexComplete) return false;
  return SD.exists(getCacheShardFileName(cacheKey));
}

// CRC-32 (reflected, poly 0xEDB88320), one table step per byte (2026-12-11; was 8 bit steps per byte, ~19 ms for a
// cover). Same values as before, so every file already on a card still checks.
static uint32_t crcTable[256];
static bool crcTableReady = false;
static void crcTableInit() {
  for (uint32_t i = 0; i < 256; i++) {
    uint32_t c = i;
    for (int b = 0; b < 8; b++) c = (c >> 1) ^ (0xEDB88320u & -(c & 1u));
    crcTable[i] = c;
  }
  crcTableReady = true;
}
static uint32_t crc32Update(uint32_t crc, const uint8_t* data, size_t len) {
  if (!crcTableReady) crcTableInit();
  for (size_t i = 0; i < len; i++) crc = (crc >> 8) ^ crcTable[(crc ^ data[i]) & 0xFF];
  return crc;
}

uint32_t computeCRC32(const uint8_t* data, size_t len) {
  return ~crc32Update(0xFFFFFFFFu, data, len);
}

// ---- Recent covers in RAM (release audit 2026-12-11: "cache hits 10x faster") ----
// A hit used to read 115,200 bytes from the card (open + read + CRC, ~75-100 ms). The covers drawn or saved most
// recently also stay in the unused top of the GIF store (animPacked, 4.5 MiB), so a hit on one is two PSRAM copies
// and a CRC (a few ms) and never touches the card. Rules, so a GIF is never harmed:
// - slots only above RAMC_FLOOR (1 MiB) and above every byte the GIF code may still read (ramcGifBytes()); a GIF
//   that starts arriving during a ~2 ms copy is still far below 1 MiB (it arrives at ~65 KB/s from offset 0);
// - nothing is written while a GIF is arriving;
// - a slot is only trusted after its CRC checks on the copy in scratch, so one a GIF wrote over falls back to the card.
#define RAMC_FLOOR (1024u * 1024u)
#define RAMC_MAX 40
struct RamCover { uint8_t key[16]; uint32_t crc; uint32_t used; bool valid; };
static RamCover ramc[RAMC_MAX];
static uint32_t ramcTick = 0;
volatile uint32_t ramcHits = 0, ramcMisses = 0;

static int ramcSlotCount() {
  if (!animPacked || animPackedCap < RAMC_FLOOR + IMAGE_SIZE) return 0;
  const size_t n = (animPackedCap - RAMC_FLOOR) / IMAGE_SIZE;
  return n > RAMC_MAX ? RAMC_MAX : (int)n;
}
static size_t ramcOffset(int j) { return animPackedCap - (size_t)(j + 1) * IMAGE_SIZE; }
// Bytes at the start of animPacked that GIF code may still read: the last GIF prepared, or one finished but not yet
// taken by loop(). Never shrinks below what a held GIF uses.
static size_t ramcGifBytes() {
  size_t used = anim.packedBytes;
  if (imageTransferComplete && completedAnim && completedImageBytes > used) used = completedImageBytes;
  return used;
}
static bool ramcGifArriving() { return imageState != WAITING_FOR_SIZE && rxAnim; }

static int ramcFind(const uint8_t* key) {
  const int n = ramcSlotCount();
  for (int j = 0; j < n; j++)
    if (ramc[j].valid && memcmp(ramc[j].key, key, 16) == 0) return j;
  return -1;
}

// loop() only: keep `src` (a whole cover) under `key`.
static void ramcPut(const uint8_t* key, const uint16_t* src) {
  if (!src || ramcGifArriving()) return;
  const int n = ramcSlotCount();
  const size_t low = max((size_t)RAMC_FLOOR, ramcGifBytes());
  int pick = ramcFind(key);
  if (pick >= 0 && ramcOffset(pick) < low) pick = -1;
  if (pick < 0) {
    uint32_t oldest = UINT32_MAX;
    for (int j = 0; j < n; j++) {
      if (ramcOffset(j) < low) continue;
      if (!ramc[j].valid) { pick = j; break; }
      if (ramc[j].used < oldest) { oldest = ramc[j].used; pick = j; }
    }
  }
  if (pick < 0) return;
  ramc[pick].valid = false;
  memcpy(animPacked + ramcOffset(pick), src, IMAGE_SIZE);
  ramc[pick].crc = computeCRC32((const uint8_t*)src, IMAGE_SIZE);
  memcpy(ramc[pick].key, key, 16);
  ramc[pick].used = ++ramcTick;
  ramc[pick].valid = true;
}

// loop() only: the cover for `key` into imageBuffer, from RAM. False = not there (or overwritten): use the card.
static bool ramcLoad(const uint8_t* key) {
  const int j = ramcFind(key);
  if (j < 0 || !composeBuffer) { ramcMisses++; return false; }
  memcpy(composeBuffer, animPacked + ramcOffset(j), IMAGE_SIZE);
  if (computeCRC32((const uint8_t*)composeBuffer, IMAGE_SIZE) != ramc[j].crc) {
    ramc[j].valid = false;  // a GIF wrote over it
    ramcMisses++;
    return false;
  }
  memcpy(imageBuffer, composeBuffer, IMAGE_SIZE);
  ramc[j].used = ++ramcTick;
  ramcHits++;
  return true;
}
static void ramcClear() {
  for (int j = 0; j < RAMC_MAX; j++) ramc[j].valid = false;
}

// Serial 'cachebench' (2026-12-11): up to 10 cached covers, each loaded once from the card (its RAM copy dropped
// first) and once from RAM, plus the card's raw read speed. Prints CB lines and a summary; the panel and the cover
// in imageBuffer are not changed (the cover is put back).
static void cacheBenchRun() {
  uint16_t* keep = (uint16_t*)ps_malloc(IMAGE_SIZE);
  if (!keep || !cacheIdxKeys) { Serial.println("CB: no memory or no index"); free(keep); return; }
  memcpy(keep, imageBuffer, IMAGE_SIZE);
  uint32_t sdSum = 0, ramSum = 0, sdMax = 0, ramMax = 0, n = 0;
  for (size_t i = 0; i < cacheIdxCap && n < 10; i++) {
    if (cacheIdxState[i] != 1) continue;
    uint8_t key[16];
    memcpy(key, cacheIdxKeys[i], 16);
    const int j = ramcFind(key);
    if (j >= 0) ramc[j].valid = false;
    uint32_t t0 = micros();
    if (!loadFromCache(key)) continue;
    const uint32_t sdUs = micros() - t0;
    t0 = micros();
    const bool ram = ramcLoad(key);
    const uint32_t ramUs = micros() - t0;
    Serial.printf("CB %u sd=%lu.%01lums ram=%s%lu.%01lums\n", (unsigned)n, sdUs / 1000, (sdUs / 100) % 10,
                  ram ? "" : "(none) ", ramUs / 1000, (ramUs / 100) % 10);
    sdSum += sdUs; sdMax = max(sdMax, sdUs);
    if (ram) { ramSum += ramUs; ramMax = max(ramMax, ramUs); }
    n++;
  }
  // Raw card speed: one cover file read straight, no CRC (the floor for a cold hit).
  uint32_t rawUs = 0;
  for (size_t i = 0; i < cacheIdxCap && cacheIdxKeys; i++) {
    if (cacheIdxState[i] != 1) continue;
    File f = SD.open(getCacheShardFileName(cacheIdxKeys[i]), FILE_READ);
    if (!f) continue;
    const uint32_t t0 = micros();
    const size_t got = f.read((uint8_t*)composeBuffer, IMAGE_SIZE);
    rawUs = micros() - t0;
    f.close();
    if (got != IMAGE_SIZE) rawUs = 0;
    break;
  }
  memcpy(imageBuffer, keep, IMAGE_SIZE);
  free(keep);
  if (!n) { Serial.println("CB: no cached covers to time"); return; }
  Serial.printf("CB summary: %u covers, card avg %lu ms max %lu ms, RAM avg %lu.%01lu ms max %lu.%01lu ms, "
                "raw read %lu KB/s, RAM slots %d\n", (unsigned)n, sdSum / n / 1000, sdMax / 1000,
                ramSum / n / 1000, (ramSum / n / 100) % 10, ramMax / 1000, (ramMax / 100) % 10,
                rawUs ? (unsigned long)(IMAGE_SIZE * 1000ULL / rawUs) : 0UL, ramcSlotCount());
}

// Load image from SD card cache
bool loadFromCache(uint8_t* cacheKey) {
  unsigned long startTime = millis();
  if (ramcLoad(cacheKey)) {
    Serial.printf("Cache HIT (RAM): %lums\n", millis() - startTime);
    return true;
  }

  // From the index: one open, no exists() search first (each searched the whole folder).
  String filename = getCacheShardFileName(cacheKey);
  File file = SD.open(filename, FILE_READ);

  if (!file) {
    Serial.println("ERROR: Cache file not found");
    cacheIndexRemove(cacheKey);  // audit 2026-12-11: or every later probe says "hit", fails, and costs a transfer
    return false;
  }

  // Audit 2026-12-11: a cover is read into scratch (composeBuffer, free between draws) with its CRC worked out as
  // each piece lands, and only a cover that checks reaches imageBuffer. Before, a short read or a bad sector left
  // garbage in imageBuffer, which the words band and the next transition read as "the picture on screen".
  // Files without the CRC trailer are refused: this firmware writes none into /cache/XY.
  const size_t fileSize = file.size();
  if (fileSize != IMAGE_SIZE + 4) {
    Serial.printf("ERROR: Cache size mismatch %d\n", (int)fileSize);
    file.close();
    removeCacheFileAndIndex(filename, cacheKey);
    return false;
  }
  uint8_t* const dst = composeBuffer ? (uint8_t*)composeBuffer : (uint8_t*)imageBuffer;
  const size_t CACHE_READ_PIECE = 16384;  // big reads (multi-block SD transfers), CRC while the cache is warm
  uint32_t crc = 0xFFFFFFFFu;
  size_t got = 0;
  while (got < IMAGE_SIZE) {
    const size_t want = min(CACHE_READ_PIECE, (size_t)IMAGE_SIZE - got);
    const size_t n = file.read(dst + got, want);
    if (n != want) break;
    crc = crc32Update(crc, dst + got, n);
    got += n;
  }
  uint8_t crcBytes[4];
  const bool readOk = got == IMAGE_SIZE && file.read(crcBytes, 4) == 4;
  file.close();
  const uint32_t expectedCrc = readOk ? ((uint32_t)crcBytes[0] | ((uint32_t)crcBytes[1] << 8) |
                                         ((uint32_t)crcBytes[2] << 16) | ((uint32_t)crcBytes[3] << 24)) : 0;
  if (!readOk || ~crc != expectedCrc) {
    Serial.printf("ERROR: Cache %s (%u of %u bytes)\n", readOk ? "CRC mismatch" : "read failed",
                  (unsigned)got, (unsigned)IMAGE_SIZE);
    cacheCRCErrors++;
    removeCacheFileAndIndex(filename, cacheKey);
    return false;
  }
  if (dst != (uint8_t*)imageBuffer) memcpy(imageBuffer, dst, IMAGE_SIZE);
  if (!cacheIndexContains(cacheKey)) cacheIndexInsert(cacheKey);
  ramcPut(cacheKey, imageBuffer);

  unsigned long loadTime = millis() - startTime;
  Serial.printf("Cache HIT: %s (load: %lums)\n", filename.c_str(), loadTime);
  return true;
}

// Save image to SD card cache
bool saveToCache(uint8_t* cacheKey, const uint16_t* src) {
  if (!src) src = imageBuffer;
  ramcPut(cacheKey, src);  // every cover drawn or saved ahead, even if the card then fails
  const unsigned long saveStart = millis();
  String filename = getCacheShardFileName(cacheKey);
  // The temp file lives in the card's root, not /cache: every create / remove / exists in /cache searches
  // ~320 long names (~330 ms each), and the old save did five of them (~2 s, owner's log 2026-12-04).
  // Only the final rename into /cache pays that once.
  const String tmpFilename = "/cache_save.tmp";

  if (SD.exists(tmpFilename)) SD.remove(tmpFilename);

  File file = SD.open(tmpFilename, FILE_WRITE);
  if (!file) {
    Serial.println("ERROR: Cannot create cache file");
    return false;
  }

  // Written in 8 KB pieces with an LED update between them: the save blocks loop() for ~0.4 s, and
  // a fresh cover's green pulse (started right before it) must animate through it like a cache hit's,
  // not sit on one frame (owner, 2026-11-23: same length as the cache green).
  size_t bytesWritten = 0;
  for (size_t off = 0; off < IMAGE_SIZE; off += 8192) {
    const size_t n = IMAGE_SIZE - off < 8192 ? IMAGE_SIZE - off : 8192;
    const size_t w = file.write((const uint8_t*)src + off, n);
    bytesWritten += w;
    ledUpdate();
    if (w != n) break;
  }
  uint32_t crc = computeCRC32((const uint8_t*)src, IMAGE_SIZE);
  uint8_t crcLE[4] = {
    (uint8_t)(crc & 0xFF),
    (uint8_t)((crc >> 8) & 0xFF),
    (uint8_t)((crc >> 16) & 0xFF),
    (uint8_t)((crc >> 24) & 0xFF)
  };
  size_t crcWritten = file.write(crcLE, 4);
  file.flush();
  ledUpdate();
  file.close();
  ledUpdate();

  if (bytesWritten != IMAGE_SIZE || crcWritten != 4) {
    Serial.printf("ERROR: Cache write failed image=%d crc=%d\n", (int)bytesWritten, (int)crcWritten);
    SD.remove(tmpFilename); // Remove incomplete file
    return false;
  }

  // Replacing a cover (rare): the index says whether there is one, and where; if it is full, ask the card.
  if (cacheIndexContains(cacheKey)) {
    SD.remove(getCacheShardFileName(cacheKey));
  } else if (!cacheIndexComplete && SD.exists(filename)) {
    SD.remove(filename);
  }
  ledUpdate();
  if (!(cacheShardMade[cacheKey[0] >> 3] & (1 << (cacheKey[0] & 7)))) {
    SD.mkdir(filename.substring(0, 9));  // "/cache/XY"
    cacheShardMade[cacheKey[0] >> 3] |= 1 << (cacheKey[0] & 7);
    cacheShardLoaded[cacheKey[0] >> 3] |= 1 << (cacheKey[0] & 7);
  }
  if (!SD.rename(tmpFilename, filename)) {
    // An old copy the index didn't know about: remove it and try once more.
    SD.remove(filename);
    if (!SD.rename(tmpFilename, filename)) {
      Serial.println("ERROR: Cache atomic rename failed");
      SD.remove(tmpFilename);
      return false;
    }
  }

  if (!cacheIndexInsert(cacheKey)) cacheIndexComplete = false;
  enforceCacheCapacityHook();
  Serial.printf("Cache SAVE: %s (%lums)\n", filename.c_str(), millis() - saveStart);
  return true;
}

// Count *.bin files in /cache (for BLE CACHE_COUNT message)
static uint32_t countCacheBinFiles() {
  cacheIndexLoadAll();  // a count needs every subfolder (only slow in the first seconds after boot)
  return cacheEntryCount;
}

void publishCacheCount() {
  String msg = "CACHE_COUNT:" + String((unsigned long)countCacheBinFiles());
  pMsgChar->setValue(msg.c_str());
  bleNotify(pMsgChar);
  Serial.printf("BLE: %s\n", msg.c_str());
}

void publishCacheStats() {
  String msg = "CACHE_HEALTH:count=" + String((unsigned long)countCacheBinFiles()) +
               ",crc=" + String((unsigned long)cacheCRCErrors) +
               ",recoveries=" + String((unsigned long)cacheRecoveries) +
               ",ver=" + String((unsigned long)CACHE_KEY_VERSION);
  pMsgChar->setValue(msg.c_str());
  bleNotify(pMsgChar);
  Serial.printf("BLE: %s\n", msg.c_str());
}

// Phase B hook: firmware owns capacity policy; currently no-op until product limits are chosen.
void enforceCacheCapacityHook() {}

void clearCacheDirectory() {
  ramcClear();  // the covers kept in RAM go with the card's
  unsigned long start = millis();
  File root = SD.open("/cache");
  if (!root || !root.isDirectory()) {
    if (root) root.close();
    clearCacheIndex();
    return;
  }
  // Collect first, delete after: removing entries while the directory is being walked can skip some.
  // getNextFileName() gives the full path ("/cache/v1_....bin"). The old loop used File::name(), which on
  // this core is the bare name, so SD.remove() failed for every file and the card was never emptied
  // (owner, 2026-11-24: "I have to delete it on the computer").
  std::vector<String> paths;
  std::vector<String> dirs;  // the subfolders (2026-12-04): their files go too, the folders stay
  auto collect = [&paths](File& dir, const char* prefix, std::vector<String>* subdirs) {
    for (;;) {
      bool isDir = false;
      String path = dir.getNextFileName(&isDir);
      if (path.length() == 0) break;
      if (!path.startsWith("/")) path = String(prefix) + path;
      if (isDir) {
        if (subdirs) subdirs->push_back(path);
        continue;
      }
      String lower = path;
      lower.toLowerCase();
      if (lower.endsWith(".bin") || lower.endsWith(".tmp")) paths.push_back(path);
    }
  };
  collect(root, "/cache/", &dirs);
  root.close();
  for (const String& d : dirs) {
    File sub = SD.open(d);
    if (sub && sub.isDirectory()) collect(sub, (d + "/").c_str(), nullptr);
    if (sub) sub.close();
  }
  uint32_t removed = 0, failed = 0;
  for (const String& path : paths) {
    if (SD.remove(path)) {
      removed++;
    } else {
      failed++;
      Serial.printf("Cache clear: could not remove %s\n", path.c_str());
    }
  }
  clearCacheIndex();
  cacheIndexComplete = failed == 0;  // a file left behind would be on SD but not in the index
  unsigned long elapsed = millis() - start;
  Serial.printf("Cache clear complete: removed=%lu failed=%lu elapsed=%lums\n", (unsigned long)removed,
                (unsigned long)failed, elapsed);
}

// ============================================================================
// Status LED — the board's WS2812B on GPIO15 (Waveshare ESP32-S3; was unused).
// Driven ONLY from loop(): neopixelWrite() uses the RMT peripheral and must not run on the tiny
// the NimBLE host task stack. Callbacks only set flags / counters that loop() already reads.
// Two styles (BLE_PROTOCOL 1.19, picked in the app, saved in NVS):
// CONSUMER (default, 2026-11-23):
//   powered on                         -> one slow rainbow (3 s) on the whole boot screen (logo's inner square
//   no phone (searching, either style) -> blue flashing, 1 s, with the screen's squares (owner, 2026-12-04)
//   phone connected (either style)     -> green (1.6 s: rise, hold, fade), then off / the song light
//   a cover is coming (miss reply, or  -> pulse (1.6 s) in the loading colour (default blue), through
//     a cache hit's TRANSITION_START)      the download and the transition, until DRAWN
//   fully drawn (DRAWN)                -> one short green pulse (0.5 s): "confirmed" (owner, 2026-11-23)
//   error                              -> three red blinks
//   low battery / charging             -> stubbed: the board has no charge-status pin, and the battery
//                                         sense (GPIO6) is not read yet (owner, 2026-11-23)
//   playing otherwise                  -> off
// DEVELOPER (the owner's rules, 2026-11-23):
//   song played before, cover on SD    -> blue while it draws, then green
//   new song, cover sent over BLE      -> orange (pulsing, brighter as the frame fills), then green
//   cover saved ahead by the queue     -> quick blue / orange flashes while it draws, then green
//     prefetch, never drawn yet
//   transfer rejected                  -> two dim red blinks
//   idle / just showing a cover        -> off
// Prefetch (store-only) transfers and prefetch probes stay dark: the song on screen isn't changing.
// ============================================================================
#define STATUS_LED_MAX 150  // ceiling out of 255 (~59%). Was 120 (~47%, "under 50%", 2026-11-22); owner
                            // asked for a little more (2026-11-23).
                            // Only lit ~1-2 s per song, ~12 mA average: no real heat.
// A cache miss means a cover is coming, but the phone first downloads and dithers it (~0.5-1.5 s).
// The LED goes orange right away (LED_WAITING) instead of sitting dark; if nothing arrives in this
// long (skip, phone gave up), it goes off.
#define LED_WAITING_TIMEOUT_MS 10000  // the app's line stays orange this long too (download + dither)
// LED_BOTH: each blue / orange half of the flash. The app's line uses the same (StripTiming.aheadFlash).
// 170 ms halves = 2.9 changes a second: under the ~3 flashes/s photosensitivity limit.
#define LED_BOTH_FLASH_MS 170

#define LED_RGB_BLUE   0x0050FF
#define LED_RGB_ORANGE 0xFF5A00
#define LED_RGB_GREEN  0x00FF00  // pure green: "it worked" (owner, 2026-12-06: Spotify green 0x1DB954 read teal)
#define LED_RGB_RED    0xFF0000

enum LedMode : uint8_t { LED_OFF, LED_CACHE, LED_NEW, LED_BOTH, LED_WAITING, LED_TRANSFER, LED_DONE, LED_ERROR,
                         LED_LOADING, LED_CONNECTED, LED_PREVIEW };  // LOADING / PREVIEW: consumer only
#define LED_PREVIEW_MS 3200           // consumer: a new loading colour pulses twice so you can see it
#define LED_PREVIEW_HOLD_MS 120000    // consumer: the colour picker's held preview gives up after this
#define LED_IDLE_RAINBOW_MS 6000      // consumer, 1.22: one colour wheel while nothing is playing
// Consumer "confirmed" after DRAWN: green rises, holds at full, then fades into the song light (owner,
// 2026-12-05: "green for its normal amount then start the fade into the other color").
#define LED_GREEN_RISE_MS  200
#define LED_GREEN_HOLD_MS  500        // full green (the old pulse's length)
#define LED_GREEN_MORPH_MS 600        // green -> the song light's colour (or -> off)
#define LED_GREEN_PULSE_MS (LED_GREEN_RISE_MS + LED_GREEN_HOLD_MS + LED_GREEN_MORPH_MS)
#define LED_LOADING_TIMEOUT_MS 12000  // consumer: a load that never finishes (phone gave up) goes dark
#define LED_ERROR_BLINK_MS 170        // three red blinks, 2.9 a second
// Consumer loading colours, index = the 1.19 colour byte. The app shows the same six.
static const uint32_t LED_LOAD_RGB[LED_LOAD_COLOURS] = {
  0x0050FF,  // blue
  0x7A28FF,  // purple
  0xFFFFFF,  // white
  0xFFA000,  // amber
  0xFF3C8C,  // pink
  0x00D2B4,  // teal
  0xFF5A00,  // orange (1.20)
  0xFFD200,  // yellow
  0x00C8FF,  // cyan
  0xB48CFF,  // lavender
  0xFF6450,  // coral
  0xFFFFFF,  // rainbow: placeholder, the hue turns instead (LED_LOAD_RAINBOW)
  0x0050FF,  // custom (1.23): placeholder, ledLoadCustomRGB is used instead (LED_LOAD_CUSTOM)
  0x0050FF,  // gradient (1.24): placeholder, ledGradientColour() is used instead (LED_LOAD_GRADIENT)
  0x000000,  // none (1.34): no loading light (LED_LOAD_NONE)
};
#define LED_GRADIENT_STEP_MS 1000  // 1.24: each gradient colour blends into the next over 1 s
#define LED_SONG_LEVEL 200        // 1.23 song light brightness (out of 255, before the caps)
#define LED_SONG_FADE_STEP_MS 3000  // 1.34 song light "fade": 3 s from one colour to the next
#define LED_SONG_FADE_MS 400      // the song light fades in after the green pulse / a settings change
#define LED_SONG_GLIDE_MS 300.0f  // a new song colour (wheel drag, swatch tap) fades into the next
#define LED_RGB_WHITE  0xFFFFFF
#define LED_SEARCH_BREATH_MS 2500   // searching for the phone: slow blue breathing (both styles)
#define LED_CONNECTED_MS 1600       // phone connected: green rises, holds, fades (both styles)
static bool ledWasReceiving = false;   // consumer: last ledPoll saw a frame arriving  // consumer: amber blink only after a phone has connected once
static inline bool ledConsumer() { return ledStyle == LED_STYLE_CONSUMER; }
static LedMode ledMode = LED_OFF;
static unsigned long ledModeSince = 0;
static uint32_t ledLastWritten = 0xFFFFFFFF;

static void ledWriteRaw(uint8_t r, uint8_t g, uint8_t b) {
  uint32_t c = ((uint32_t)r << 16) | ((uint32_t)g << 8) | b;
  if (c == ledLastWritten) return;  // skip redundant RMT writes (loop runs ~100x/s)
  ledLastWritten = c;
  neopixelWrite(STATUS_LED_PIN, r, g, b);  // core handles the WS2812 GRB byte order
}

// level 0..255 is scaled into 0..STATUS_LED_MAX, then by the app's status-light setting.
static void ledShow(uint32_t rgb, uint16_t level) {
  uint32_t k = (uint32_t)level * STATUS_LED_MAX / 255 * statusLedLevel / 255;
  ledWriteRaw((uint8_t)(((rgb >> 16) & 0xFF) * k / 255),
              (uint8_t)(((rgb >> 8) & 0xFF) * k / 255),
              (uint8_t)((rgb & 0xFF) * k / 255));
}

// 0..255 on a cosine: 0 at t = 0, 255 at half the period.
static uint16_t ledWave(unsigned long t, unsigned long period) {
  const float x = (float)(t % period) / (float)period;
  return (uint16_t)((1.0f - cosf(x * 2.0f * (float)M_PI)) * 127.5f);
}

// Hue 0..1535 at full saturation.
static uint32_t ledHue(uint32_t h) {
  h %= 1536;
  const uint32_t f = h & 0xFF;
  switch (h >> 8) {
    case 0: return 0xFF0000 | (f << 8);
    case 1: return ((255 - f) << 16) | 0x00FF00;
    case 2: return 0x00FF00 | f;
    case 3: return ((255 - f) << 8) | 0x0000FF;
    case 4: return (f << 16) | 0x0000FF;
    default: return 0xFF0000 | (255 - f);
  }
}

// Fades from each colour in `list` to the next, `stepMs` each, looping. No colours = `none`.
static uint32_t ledFadeThrough(const volatile uint32_t* list, uint8_t n, unsigned long t, unsigned long stepMs,
                               uint32_t none) {
  if (n == 0) return none;
  if (n == 1) return list[0];
  const uint8_t i = (t / stepMs) % n;
  const uint32_t a = list[i], b = list[(i + 1) % n];
  // Smoothstep, so each colour rests a moment instead of the fade turning sharply at it.
  const float x = (float)(t % stepMs) / (float)stepMs;
  const uint32_t f = (uint32_t)(x * x * (3.0f - 2.0f * x) * 255.0f);  // 0..255
  uint32_t out = 0;
  for (int shift = 16; shift >= 0; shift -= 8) {
    const uint32_t ca = (a >> shift) & 0xFF, cb = (b >> shift) & 0xFF;
    out |= ((ca * (255 - f) + cb * f) / 255) << shift;
  }
  return out;
}

// 1.24 gradient loading colour: 1 s per colour. No colours = blue.
static uint32_t ledGradientColour(unsigned long t) {
  return ledFadeThrough(ledGradient, ledGradientCount, t, LED_GRADIENT_STEP_MS, LED_LOAD_RGB[0]);
}

// 1.34 song light "fade": LED_SONG_FADE_STEP_MS per colour. No colours = the static song colour.
static uint32_t ledSongFadeColour(unsigned long t) {
  return ledFadeThrough(ledSongFade, ledSongFadeCount, t, LED_SONG_FADE_STEP_MS, ledSongRGB);
}

// Stubs (owner, 2026-11-23): the board has no charge-status pin, and reading the battery sense on GPIO6
// was not approved yet. Low battery would be a brief red blink every ~10 s; charging steady green.
static bool ledBatteryLow() { return false; }
static bool ledCharging() { return false; }

// Moves the shown colour toward `target` (~settleMs to settle), so a GIF's frame colours glide, and a new
// song colour fades into the next instead of restarting. A first call after a pause snaps to the target.
static uint32_t ledGlide(uint32_t target, unsigned long now, float settleMs = 150.0f) {
  static float gr = 0, gg = 0, gb = 0;
  static unsigned long last = 0;
  const float dt = last ? (float)(now - last) : 1000.0f;
  last = now;
  const float k = (dt >= 150.0f || dt >= settleMs) ? 1.0f : dt / settleMs;
  gr += (((target >> 16) & 0xFF) - gr) * k;
  gg += (((target >> 8) & 0xFF) - gg) * k;
  gb += ((target & 0xFF) - gb) * k;
  return ((uint32_t)(gr + 0.5f) << 16) | ((uint32_t)(gg + 0.5f) << 8) | (uint32_t)(gb + 0.5f);
}

// The colour the consumer idle light shows next for the song on the board (false = it stays dark).
static bool ledSongTarget(unsigned long now, uint32_t* rgb) {
  if (!deviceConnected || ledIdleRainbow) return false;
  if (animActive && ledSongMode == LED_SONG_ALBUM) {
    *rgb = animFrameRGB[animIndex < ANIM_MAX_FRAMES ? animIndex : 0];
    return true;
  }
  switch (ledSongMode) {
    case LED_SONG_RAINBOW: *rgb = ledHue((now % ledSongRainbowMs) * 1536 / ledSongRainbowMs); return true;
    case LED_SONG_ALBUM: *rgb = ledBoardAlbumValid ? (uint32_t)ledBoardAlbumRGB : (uint32_t)ledSongRGB; return true;
    case LED_SONG_COLOUR: *rgb = ledSongRGB; return true;
    case LED_SONG_FADE: *rgb = ledSongFadeColour(now); return true;
    default: return false;
  }
}

// Searching for the phone (not connected): blue flashing, both styles (owner, 2026-12-04: "for bluetooth
// searching should flash blue everything"; was slow breathing). In step with the waiting screen's squares
// (searchFlashOn, shared with waitingScreenFlashStep() in loop()).
static void ledSearching(unsigned long now) {
  ledShow(LED_RGB_BLUE, searchFlashOn(now) ? 255 : 0);
}

// HSV -> 0xRRGGBB (h 0..1, s and v 0..1).
static uint32_t introHSV(float h, float sat, float v) {
  h -= floorf(h);
  const int hi = (int)(h * 6) % 6;
  const float f = h * 6 - (int)(h * 6);
  const float p = v * (1 - sat), q = v * (1 - f * sat), t = v * (1 - (1 - f) * sat);
  float r, g, b;
  switch (hi) {
    case 0: r = v; g = t; b = p; break;
    case 1: r = q; g = v; b = p; break;
    case 2: r = p; g = v; b = t; break;
    case 3: r = p; g = q; b = v; break;
    case 4: r = t; g = p; b = v; break;
    default: r = v; g = p; b = q; break;
  }
  return ((uint32_t)(r * 255 + 0.5f) << 16) | ((uint32_t)(g * 255 + 0.5f) << 8) | (uint32_t)(b * 255 + 0.5f);
}

static inline uint16_t introTo565(uint32_t rgb) {
  return (uint16_t)((((rgb >> 16) & 0xF8) << 8) | (((rgb >> 8) & 0xFC) << 3) | ((rgb & 0xFF) >> 3));
}

// The screen's sRGB colour on the LED: its PWM is linear light, so decode (gamma 2.2) to look the same.
static uint32_t introLedFromScreen(uint32_t rgb) {
  auto lin = [](uint32_t c) { return (uint32_t)(powf(c / 255.0f, 2.2f) * 255.0f + 0.5f); };
  return (lin((rgb >> 16) & 0xFF) << 16) | (lin((rgb >> 8) & 0xFF) << 8) | lin(rgb & 0xFF);
}

// Power-on, the same as the app's launch (LaunchIntro, owner 2026-12-06: "just like the one on the app"): the logo
// and "the box" in ink, and only the logo's small square turning through the rainbow (one turn per 2.5 s, 85 %
// saturation) for 1.1 s, then easing onto the ink colour over 0.35 s. The status LED shows the same colour.
// BLE is already advertising.
#define INTRO_RAINBOW_MS 1100
#define INTRO_SETTLE_MS  350
#define INTRO_TURN_MS    2500
static void bootRainbow() {
  int16_t ix, iy, is;
  boxLogoInner((DISPLAY_WIDTH - BOOT_LOGO_SIDE) / 2, BOOT_LOGO_Y, BOOT_LOGO_SIDE, &ix, &iy, &is);
  const unsigned long start = millis();
  uint32_t last = 0;
  for (;;) {
    const unsigned long t = millis() - start;
    if (t >= INTRO_RAINBOW_MS + INTRO_SETTLE_MS) break;
    uint32_t rgb = introHSV((float)t / INTRO_TURN_MS, 0.85f, 1.0f);
    if (t < INTRO_RAINBOW_MS) last = rgb;
    uint16_t c565 = introTo565(rgb);
    float led = 1.0f;
    if (t >= INTRO_RAINBOW_MS) {
      // Ease from the last rainbow colour onto the ink (the LED fades out meanwhile).
      float k = (float)(t - INTRO_RAINBOW_MS) / INTRO_SETTLE_MS;
      k = k * k * (3 - 2 * k);
      c565 = box565Lerp(introTo565(last), boxFg(), k);
      rgb = last;
      led = 1.0f - k;
    }
    ledShow(introLedFromScreen(rgb), (uint16_t)(255 * led));
    gfx->fillRect(ix, iy, is, is, c565);
    delay(16);
  }
  gfx->fillRect(ix, iy, is, is, boxFg());
  ledWriteRaw(0, 0, 0);  // loop() takes over (blue searching light) right after
}

// After the intro with no phone yet: the boot screen moves into the waiting screen (the logo slides up and
// grows, "the box" fades out, the title and the grey line fade in, the small square turns blue), like the app's
// intro handing over to the app. Each frame is drawn in composeBuffer and sent whole, so nothing flickers.
#define INTRO_MOVE_MS 520
static void bootToWaiting() {
  uint16_t* frame = composeBuffer;
  if (!frame) { showWaitingScreen(); return; }
  const unsigned long start = millis();
  for (;;) {
    const unsigned long t = millis() - start;
    float k = t >= INTRO_MOVE_MS ? 1.0f : (float)t / INTRO_MOVE_MS;
    k = k * k * (3 - 2 * k);
    boxCanvas = frame;
    boxFillScreen(boxBg());
    const int16_t side = (int16_t)(BOOT_LOGO_SIDE + (STATUS_MARK_SIDE - BOOT_LOGO_SIDE) * k + 0.5f);
    const int16_t y = (int16_t)(BOOT_LOGO_Y + (STATUS_MARK_Y - BOOT_LOGO_Y) * k + 0.5f);
    boxLogoMark((DISPLAY_WIDTH - side) / 2, y, side, boxFg(), box565Lerp(boxFg(), BOX_BLUE, k));
    const float wordFade = fminf(1.0f, k * 2.0f);
    if (wordFade < 1.0f) {
      boxTextCentred(BoxFontWordmark, "the box", (int16_t)(BOOT_WORD_Y + 10 * k), box565Lerp(boxFg(), boxBg(), wordFade));
    }
    const float textIn = fmaxf(0.0f, k * 2.0f - 1.0f);
    if (textIn > 0) {
      boxTextCentred(BoxFontTitle, "open the app", STATUS_TITLE_Y, box565Lerp(boxBg(), boxFg(), textIn));
      boxTextCentred(BoxFontMono, "BLUETOOTH \x7F SEARCHING", STATUS_SUB_Y, box565Lerp(boxBg(), boxSub(), textIn));
    }
    boxCanvas = nullptr;
    gfx->drawPixel(0, 0, frame[0]);  // window resync, as fillScreenResynced
    gfx->draw16bitRGBBitmap(0, 0, frame, DISPLAY_WIDTH, DISPLAY_HEIGHT);
    if (t >= INTRO_MOVE_MS || deviceConnected) break;
    delay(8);
  }
  if (deviceConnected) {
    showBootScreen();  // the phone came in mid-move: back to the logo while its cover comes
  } else {
    showWaitingScreen();  // the same picture as the last frame, now with its state (flash, boardScreen)
  }
}

// Consumer style. Returns true when it drew the LED (false = the shared modes below, i.e. LED_ERROR).
static bool ledUpdateConsumer(unsigned long t) {
  switch (ledMode) {
    case LED_OFF: {
      const unsigned long now = millis();
      if (!deviceConnected) {
        ledSearching(now);  // owner, 2026-12-04: blue while searching (was white breathing / amber blink)
      } else if (animActive && ledSongMode == LED_SONG_ALBUM) {
        // A GIF is playing and the song light is "album colour": the LED follows each frame's colour
        // (worked out when the GIF arrived), gliding so fast GIFs don't flicker. Wins over the idle rainbow
        // (a GIF is often up with nothing playing).
        const uint16_t level = t < LED_SONG_FADE_MS ? (uint16_t)(t * LED_SONG_LEVEL / LED_SONG_FADE_MS)
                                                    : LED_SONG_LEVEL;
        ledShow(ledGlide(animFrameRGB[animIndex < ANIM_MAX_FRAMES ? animIndex : 0], now), level);
      } else if (ledIdleRainbow) {
        // 1.22: nothing playing on Spotify: a slow rainbow, one colour wheel every 6 s.
        ledShow(ledHue((now % LED_IDLE_RAINBOW_MS) * 1536 / LED_IDLE_RAINBOW_MS), 200);
      } else if (ledSongMode != LED_SONG_OFF) {
        // 1.23: a song is on the board: rainbow, the static colour or the album's colour, faded in after
        // the green pulse (ledModeSince is reset when it ends) or a settings change.
        const uint16_t level = t < LED_SONG_FADE_MS ? (uint16_t)(t * LED_SONG_LEVEL / LED_SONG_FADE_MS)
                                                    : LED_SONG_LEVEL;
        if (ledSongMode == LED_SONG_RAINBOW) {
          ledShow(ledHue((now % ledSongRainbowMs) * 1536 / ledSongRainbowMs), level);
        } else if (ledSongMode == LED_SONG_FADE) {
          ledShow(ledGlide(ledSongFadeColour(now), now, LED_SONG_GLIDE_MS), level);
        } else if (ledSongMode == LED_SONG_ALBUM && ledBoardAlbumValid) {
          ledShow(ledBoardAlbumRGB, level);
        } else {
          ledShow(ledGlide(ledSongRGB, now, LED_SONG_GLIDE_MS), level);
        }
      } else if (ledCharging()) {
        ledShow(LED_RGB_GREEN, 120);
      } else if (ledBatteryLow() && (now % 10000) < 150) {
        ledShow(LED_RGB_RED, 160);
      } else {
        ledWriteRaw(0, 0, 0);
      }
      return true;
    }
    case LED_PREVIEW:  // the loading pulse, twice, after the colour changed in the app
    case LED_LOADING:
      if (t >= (ledMode == LED_PREVIEW ? (ledPreviewHold ? LED_PREVIEW_HOLD_MS : LED_PREVIEW_MS)
                                       : LED_LOADING_TIMEOUT_MS)) {
        ledPreviewHold = false;
        ledMode = LED_OFF;
        ledWriteRaw(0, 0, 0);
        return true;
      }
      // "A cover is coming": pulse in the loading colour, starting bright, 100% -> 25% -> 100% every 1.6 s.
      {
        const uint8_t c = ledLoadColour % LED_LOAD_COLOURS;
        if (c == LED_LOAD_NONE) {
          // 1.34 "none": no pulse. While loading the song light stays (if there is one); a preview is dark.
          uint32_t keep = 0;
          if (ledMode == LED_LOADING && ledSongTarget(millis(), &keep)) ledShow(keep, LED_SONG_LEVEL);
          else ledWriteRaw(0, 0, 0);
          return true;
        }
        // Rainbow loading colour: one full hue turn per ledLoadRainbowMs (0.8 s default: cached covers draw
        // in about a second). 1.34: the app sets the speed.
        const uint32_t rgb = c == LED_LOAD_RAINBOW ? ledHue((t % ledLoadRainbowMs) * 1536 / ledLoadRainbowMs)
                           : c == LED_LOAD_CUSTOM  ? (uint32_t)ledLoadCustomRGB
                           : c == LED_LOAD_GRADIENT ? ledGradientColour(t)
                                                   : LED_LOAD_RGB[c];
        ledShow(rgb, 255 - ledWave(t, 1600) * 191 / 255);
      }
      return true;
    case LED_DONE: {
      // "Confirmed, on the board": green rises, then morphs straight into the song light's colour
      // (owner, 2026-12-04: "fade/transform into the next colour") instead of going dark first.
      // With no song light it fades out as before.
      const unsigned long now = millis();
      uint32_t next = 0;
      const bool hasNext = ledSongTarget(now, &next);
      const unsigned long rise = LED_GREEN_RISE_MS;
      if (t >= LED_GREEN_PULSE_MS) {
        ledMode = LED_OFF;
        // 1.23: the song light fades in from here; after a morph it is already at full level.
        ledModeSince = hasNext ? now - LED_SONG_FADE_MS : now;
        if (!hasNext) ledWriteRaw(0, 0, 0);
        return true;
      }
      if (t < rise) {
        ledShow(LED_RGB_GREEN, (uint16_t)(sinf((float)t / (float)rise * (float)M_PI_2) * 255.0f));
        return true;
      }
      if (t < rise + LED_GREEN_HOLD_MS) {
        ledShow(LED_RGB_GREEN, 255);
        return true;
      }
      const float k = (float)(t - rise - LED_GREEN_HOLD_MS) / (float)LED_GREEN_MORPH_MS;  // 0..1
      const float e = k * k * (3.0f - 2.0f * k);                               // smoothstep
      if (!hasNext) {
        ledShow(LED_RGB_GREEN, (uint16_t)((1.0f - e) * 255.0f));
        return true;
      }
      uint32_t mix = 0;
      for (int shift = 16; shift >= 0; shift -= 8) {
        const float ca = (float)((LED_RGB_GREEN >> shift) & 0xFF), cb = (float)((next >> shift) & 0xFF);
        mix |= (uint32_t)(ca + (cb - ca) * e + 0.5f) << shift;
      }
      ledShow(mix, (uint16_t)(255.0f + ((float)LED_SONG_LEVEL - 255.0f) * e));
      return true;
    }
    default:
      return false;
  }
}

static void ledUpdate() {
  unsigned long t = millis() - ledModeSince;
  if (ledConsumer() && ledUpdateConsumer(t)) return;
  switch (ledMode) {
    case LED_OFF:
      if (!deviceConnected) ledSearching(millis());  // blue while searching, as in the consumer style
      else ledWriteRaw(0, 0, 0);
      break;
    case LED_LOADING:
    case LED_PREVIEW:
      ledWriteRaw(0, 0, 0);
      break;
    case LED_CONNECTED:
      // Owner, 2026-12-04: "when it connects it should go green". Rise 150 ms, hold, fade out by 1.6 s;
      // then the idle / song light (consumer) or dark (developer) takes over.
      if (t >= LED_CONNECTED_MS) { ledMode = LED_OFF; ledModeSince = millis(); ledWriteRaw(0, 0, 0); break; }
      if (t < 150) ledShow(LED_RGB_GREEN, (uint16_t)(t * 255 / 150));
      else if (t < 1100) ledShow(LED_RGB_GREEN, 255);
      else ledShow(LED_RGB_GREEN, (uint16_t)(255 - (t - 1100) * 255 / (LED_CONNECTED_MS - 1100)));
      break;
    case LED_CACHE:
      ledShow(LED_RGB_BLUE, 255);  // solid while the SD lookup / cache-hit draw blocks loop()
      break;
    case LED_BOTH:
      // A song played for the first time whose cover is already on SD (saved ahead from the queue):
      // quick blue / orange flashes for the whole draw ("on the card" + "new"). Stepped from fwWaitUs.
      ledShow(((t / LED_BOTH_FLASH_MS) % 2) ? LED_RGB_ORANGE : LED_RGB_BLUE, 255);
      break;
    case LED_NEW:
      // 1.17: a song new to the person drawn from SD (prefetched): the transfer orange, solid,
      // because the draw blocks loop() and nothing could animate it.
      ledShow(LED_RGB_ORANGE, 255);
      break;
    case LED_WAITING:  // same orange pulse at the 0% brightness (receivedBytes is 0 here)
      if (t >= LED_WAITING_TIMEOUT_MS) { ledMode = LED_OFF; ledWriteRaw(0, 0, 0); break; }
      // fall through
    case LED_TRANSFER: {
      // Base brightness follows progress (40% -> 100%); a 1.2 s triangle pulse rides on top.
      // Progress is against this frame's wire size: a compressed frame (1.11) is smaller than
      // IMAGE_SIZE. Both are written on the NimBLE host task; a torn read only nudges brightness.
      uint32_t want = expectedSize;
      if (want == 0 || want > IMAGE_SIZE) want = IMAGE_SIZE;
      uint32_t got = ledMode == LED_WAITING ? 0 : receivedBytes;
      if (got > want) got = want;
      uint32_t base = 100 + (got * 155) / want;
      uint32_t phase = t % 1200;
      uint32_t tri = phase < 600 ? phase : 1200 - phase;  // 0..600
      uint32_t pulse = 150 + (tri * 105) / 600;            // 150..255
      ledShow(LED_RGB_ORANGE, (uint16_t)(base * pulse / 255));
      break;
    }
    case LED_DONE:
      if (t < 220) ledShow(LED_RGB_GREEN, 255);
      else if (t < 720) ledShow(LED_RGB_GREEN, (uint16_t)(255 - (t - 220) * 255 / 500));
      else { ledMode = LED_OFF; ledWriteRaw(0, 0, 0); }
      break;
    case LED_ERROR:
      if (t < LED_ERROR_BLINK_MS * 5) ledShow(LED_RGB_RED, ((t / LED_ERROR_BLINK_MS) % 2) ? 0 : 140);  // 3 blinks
      else { ledMode = LED_OFF; ledWriteRaw(0, 0, 0); }
      break;
  }
}

// BLE_PROTOCOL 1.18: "DRAWN" goes out the moment the cover is fully on screen, together with the green
// LED (fresh frames: before the SD save and ACK; cache hits: after the draw). The app pops its
// "new" / "cache" word on it, so the word appears when the keychain turns green.
static void notifyDrawn() {
  if (!pMsgChar || !deviceConnected) return;
  pMsgChar->setValue("DRAWN");
  bleNotify(pMsgChar);
}

static void ledSetMode(LedMode m) {
  if (ledConsumer()) {
    // Consumer: every per-song colour is one "loading" pulse, from the cache check until DRAWN. A
    // change between them keeps the pulse going (no restart).
    if (m == LED_CACHE || m == LED_NEW || m == LED_BOTH || m == LED_WAITING || m == LED_TRANSFER) m = LED_LOADING;
    if (m == LED_LOADING && ledMode == LED_LOADING) { ledUpdate(); return; }
  } else if (m == LED_LOADING || m == LED_PREVIEW) {
    return;  // consumer-only effects
  }
  ledMode = m;
  ledModeSince = millis();
  ledUpdate();  // show it now: the caller may be about to block on SD or a transition
}

// The app mirrors this LED from BLE messages, so every change happens right next to the notify the app
// reacts to (owner, 2026-11-23: "exact mirror"): a cache hit lights blue / the saved-ahead flashes with
// TRANSITION_START (not before the SD load), a miss goes orange with its reply, green goes with DRAWN.
static LedMode ledAtDrawStart = LED_OFF;
static void ledApplyDrawStart() {
  if (ledConsumer()) {
    // Consumer: the loading-colour pulse runs through the transition (a cache hit starts it here; a new
    // cover has had it since the miss reply and keeps its phase). Green comes with DRAWN.
    ledAtDrawStart = LED_OFF;
    ledSetMode(LED_LOADING);
    return;
  }
  if (ledAtDrawStart == LED_OFF) return;
  ledSetMode(ledAtDrawStart);
  ledAtDrawStart = LED_OFF;
}

// Once per loop(): pick up callback-side state, then animate.
static void ledPoll() {
  if (ledErrorPending) {
    ledErrorPending = false;
    ledSetMode(LED_ERROR);
  }
  if (ledPrefsDirty) {
    ledPrefsDirty = false;
    Preferences prefs;
    if (prefs.begin("lights", false)) {
      prefs.putUChar("style", ledStyle);
      prefs.putUChar("colour", ledLoadColour);
      prefs.end();
    }
    // Style switched: drop whatever the other style was showing.
    if (ledStyleChanged) ledSetMode(LED_OFF);
    ledStyleChanged = false;
    // New loading colour (consumer, nothing else lit): pulse it twice right away so it can be seen.
    if (ledColourChanged && ledConsumer() && deviceConnected && ledMode == LED_OFF) ledSetMode(LED_PREVIEW);
    ledColourChanged = false;
  }
  if (ledPreviewHoldChanged) {
    ledPreviewHoldChanged = false;
    // 1.21: the app's colour picker opened / closed. A held preview keeps its phase across colour changes
    // (the colour is read every frame).
    if (ledPreviewHold && ledConsumer() && deviceConnected && (ledMode == LED_OFF || ledMode == LED_PREVIEW)) {
      if (ledMode != LED_PREVIEW) ledSetMode(LED_PREVIEW);
      else ledModeSince = millis();  // restart the 2-minute limit
    } else if (!ledPreviewHold && ledMode == LED_PREVIEW) {
      ledSetMode(LED_OFF);
    }
  }
  if (ledSongChanged) {
    ledSongChanged = false;
    // 1.23: a new song-light mode / colour shows at once (fading in) when nothing else is lit. A held
    // loading-colour preview gives way so the choice can be seen; picking a loading colour brings it back.
    // During a load / green pulse nothing changes: the new album colour appears after the green.
    if (ledConsumer() && deviceConnected && (ledMode == LED_OFF || ledMode == LED_PREVIEW)) {
      ledMode = LED_OFF;
      ledModeSince = millis();
    }
  }
  bool receiving = deviceConnected && imageState == RECEIVING_DATA &&
                   pendingTransition != TRANSITION_STORE_ONLY;
  const LedMode receivingMode = ledConsumer() ? LED_LOADING : LED_TRANSFER;
  // Consumer: a frame that stops arriving without completing (skip / app suspended) ends the pulse, like
  // developer style's LED_TRANSFER -> off below. A cache check clears ledWasReceiving first, so the next
  // song's pulse is not cut.
  if (ledConsumer() && ledWasReceiving && !receiving && !imageTransferComplete && ledMode == LED_LOADING) {
    ledSetMode(LED_OFF);
  }
  ledWasReceiving = receiving;
  if (receiving && ledMode != receivingMode && ledMode != LED_ERROR) {
    ledSetMode(LED_TRANSFER);
  } else if (!receiving && ledMode == LED_TRANSFER && !imageTransferComplete) {
    ledSetMode(LED_OFF);  // frame abandoned (skip / resync / disconnect)
  }
  ledUpdate();
}

// ---- 1.25 animation playback (loop() only) ----

// Hue 0..1 (0 = red) of an RGB colour whose max is mx and spread d (> 0).
static float glowHue(float r, float g, float b, float mx, float d) {
  float h;
  if (mx == r) h = (g - b) / d;
  else if (mx == g) h = 2.0f + (b - r) / d;
  else h = 4.0f + (r - g) / d;
  h /= 6.0f;
  if (h < 0) h += 1.0f;
  return h >= 1.0f ? 0.0f : h;
}

// The LED colour for one frame: a port of the app's AlbumLightColour (owner, 2026-11-24: "the most of each
// colour per frame"). Clearly coloured pixels vote for one of 24 hue buckets; the strongest bucket with its
// neighbours gives the hue, at full brightness and the frame's own saturation, gamma-decoded (2.2) for the
// LED's linear PWM. Little colour: the most vivid one. Almost none (black and white): white.
static uint32_t frameGlowColour(const uint16_t* px, size_t pixels) {
  const int B = 24;
  float aw[B] = {0}, ar[B] = {0}, ag[B] = {0}, ab[B] = {0};  // one vote per coloured pixel
  float vw[B] = {0}, vr[B] = {0}, vg[B] = {0}, vb[B] = {0};  // fallback, weighted to vivid pixels
  int samples = 0, voters = 0;
  float vividTotal = 0;
  for (size_t i = 0; i < pixels; i += 7) {
    samples++;
    const uint16_t v = px[i];
    const float r = ((v >> 11) & 0x1F) / 31.0f, g = ((v >> 5) & 0x3F) / 63.0f, b = (v & 0x1F) / 31.0f;
    const float mx = fmaxf(r, fmaxf(g, b)), d = mx - fminf(r, fminf(g, b));
    if (mx <= 0.12f || d <= 0) continue;
    const float s = d / mx;
    if (s <= 0.18f) continue;
    int k = (int)(glowHue(r, g, b, mx, d) * B);
    if (k >= B) k = B - 1;
    const float w = s * s * mx;
    vw[k] += w; vr[k] += r * w; vg[k] += g * w; vb[k] += b * w; vividTotal += w;
    if (s > 0.25f && mx > 0.2f) { aw[k] += 1; ar[k] += r; ag[k] += g; ab[k] += b; voters++; }
  }
  if (samples == 0) return 0xFFFFFF;
  const float *W, *R, *G, *Bl;
  if (voters >= samples * 0.03f) { W = aw; R = ar; G = ag; Bl = ab; }
  else if (vividTotal > samples * 0.01f) { W = vw; R = vr; G = vg; Bl = vb; }
  else return 0xFFFFFF;
  int best = 0;
  float bestScore = -1;
  for (int k = 0; k < B; k++) {
    const float score = W[(k + B - 1) % B] + W[k] + W[(k + 1) % B];
    if (score > bestScore) { bestScore = score; best = k; }
  }
  float w = 0, r = 0, g = 0, b = 0;
  for (int j = -1; j <= 1; j++) {
    const int k = (best + B + j) % B;
    w += W[k]; r += R[k]; g += G[k]; b += Bl[k];
  }
  if (w <= 0) return 0xFFFFFF;
  r /= w; g /= w; b /= w;
  const float mx = fmaxf(r, fmaxf(g, b)), d = mx - fminf(r, fminf(g, b));
  if (mx <= 0 || d <= 0) return 0xFFFFFF;
  const float h = glowHue(r, g, b, mx, d);
  const float s = fminf(1.0f, d / mx * 1.15f);
  // HSV (v = 1) -> RGB, then gamma 2.2 per channel.
  const int hi = (int)(h * 6) % 6;
  const float f = h * 6 - (int)(h * 6);
  const float p = 1 - s, q = 1 - f * s, t = 1 - (1 - f) * s;
  float rr, gg, bb;
  switch (hi) {
    case 0: rr = 1; gg = t; bb = p; break;
    case 1: rr = q; gg = 1; bb = p; break;
    case 2: rr = p; gg = 1; bb = t; break;
    case 3: rr = p; gg = q; bb = 1; break;
    case 4: rr = t; gg = p; bb = 1; break;
    default: rr = 1; gg = p; bb = q; break;
  }
  auto lin = [](float c) { return (uint32_t)(powf(c, 2.2f) * 255.0f + 0.5f); };
  return (lin(rr) << 16) | (lin(gg) << 8) | lin(bb);
}

// The cover now on the panel decides the album-colour song light (mode 3), before the green pulse, so
// the colour after the green is already this song's. ~2,000 samples: a millisecond or two.
static void ledTakeAlbumColourFromPanel() {
  ledBoardAlbumRGB = frameGlowColour(imageBuffer, (size_t)DISPLAY_WIDTH * DISPLAY_HEIGHT);
  ledBoardAlbumValid = true;
}

static inline uint16_t animDelayMs(uint16_t i) {
  const uint16_t* delays = (const uint16_t*)animFrames;
  uint16_t d = delays[i];
  if (d < ANIM_MIN_DELAY_MS) d = ANIM_MIN_DELAY_MS;
  if (d > ANIM_MAX_DELAY_MS) d = ANIM_MAX_DELAY_MS;
  return d;
}

// Frame `i` of the animation into imageBuffer (240x240; a 120 frame is pixel-doubled).
static void animRenderFrame(uint16_t i) {
  animEnsureFrame(i);
  const size_t px = (size_t)anim.side * anim.side;
  const uint16_t* src = (const uint16_t*)(animFrames + (size_t)anim.count * 2) + (animStream ? 0 : (size_t)i * px);
  if (anim.side == DISPLAY_WIDTH) {
    memcpy(imageBuffer, src, IMAGE_SIZE);
    return;
  }
  for (int y = 0; y < anim.side; y++) {
    const uint16_t* s = src + (size_t)y * anim.side;
    uint16_t* d = imageBuffer + (size_t)(2 * y) * DISPLAY_WIDTH;
    for (int x = 0; x < anim.side; x++) d[2 * x] = d[2 * x + 1] = s[x];
    memcpy(d + DISPLAY_WIDTH, d, DISPLAY_WIDTH * sizeof(uint16_t));
  }
}

// Something else is about to draw (a cover, a photo, a new GIF): stop, and leave the frame on screen as
// the old picture for that transition (runTransition reads prevBuffer).
static void animStop() {
  if (!animActive) return;
  animActive = false;
  if (prevBuffer) memcpy(prevBuffer, imageBuffer, IMAGE_SIZE);
  Serial.println("Animation stopped");
}

// BLE_PROTOCOL 1.35: "ANIM_LOOP:<ms>" when the GIF shows frame 0 (its start, then every loop), <ms> = how long
// the loop just finished really took (0 at the start). The app restarts its copy then and plays it at that
// length, so it stays in step (owner, 2026-12-06: "the gifs on board isnt synced with the ones on app"); the
// board runs slower than the GIF's own timing when it decodes 240 px frames as it plays.
static unsigned long animLoopStartAt = 0;
// 1.36: puts the cover back under the band (from imageBuffer, which holds the song cover without it).
static void songTextRestore() {
  if (!songTextShown) return;
  songTextShown = false;
  if (!shownSongKeyValid || !songTextShownRows) return;
  const int y0 = songTextShownPos == 1 ? 0 : DISPLAY_HEIGHT - songTextShownRows;
  gfx->drawPixel(0, y0, imageBuffer[y0 * DISPLAY_WIDTH]);  // panel-window resync, see runTransition
  gfx->draw16bitRGBBitmap(0, y0, imageBuffer + y0 * DISPLAY_WIDTH, DISPLAY_WIDTH, songTextShownRows);
}

static inline bool songTextBit(int r, int x, int rows) {
  if (r < 0 || r >= rows || x < 0 || x >= DISPLAY_WIDTH) return false;
  return songTextMask[r * SONG_TEXT_ROW_BYTES + (x >> 3)] & (0x80 >> (x & 7));
}

// Styles: 0 = black band, white words (night); 1 = white band, black words (day); 2 = no band: white words with
// a 2 px black edge straight on the art, which is dimmed a little under them. Position 0 = bottom, 1 = top.
static void songTextApply() {
  if (st2Shown) st2Remove(false);  // 1.37 words are up: a 1.36 message replaces them
  const uint8_t rows = songTextRxRows;
  const bool hide = songTextRxTotal == 0 || rows == 0;
  if (hide) { songTextRestore(); Serial.println("Song text: off"); return; }
  if (!songTextPx || !shownSongKeyValid || memcmp(songTextRxTag, shownSongKey, 4) != 0) {
    Serial.println("Song text: not the cover on screen, ignored");
    return;
  }
  if (songTextShown && (songTextShownRows != rows || songTextShownPos != songTextRxPos)) songTextRestore();
  songTextShown = false;
  memcpy(songTextMask, songTextRx, (size_t)rows * SONG_TEXT_ROW_BYTES);
  const uint8_t style = songTextRxStyle, pos = songTextRxPos;
  const int y0 = pos == 1 ? 0 : DISPLAY_HEIGHT - rows;
  for (int r = 0; r < rows; r++) {
    for (int x = 0; x < DISPLAY_WIDTH; x++) {
      const bool on = songTextBit(r, x, rows);
      uint16_t c;
      if (style == 0) c = on ? 0xFFFF : 0x0000;
      else if (style == 1) c = on ? 0x0000 : 0xFFFF;
      else if (on) c = 0xFFFF;
      else {
        bool edge = false;
        for (int dy = -2; dy <= 2 && !edge; dy++)
          for (int dx = -2; dx <= 2 && !edge; dx++)
            if ((dx || dy) && dx * dx + dy * dy <= 5 && songTextBit(r + dy, x + dx, rows)) edge = true;
        if (edge) c = 0x0000;
        else {  // the art at 3/4
          const uint16_t a = imageBuffer[(y0 + r) * DISPLAY_WIDTH + x];
          const uint16_t rr = ((a >> 11) & 31) * 3 / 4, gg = ((a >> 5) & 63) * 3 / 4, bb = (a & 31) * 3 / 4;
          c = (rr << 11) | (gg << 5) | bb;
        }
      }
      songTextPx[r * DISPLAY_WIDTH + x] = c;
    }
  }
  gfx->drawPixel(0, y0, songTextPx[0]);  // panel-window resync, see runTransition
  gfx->draw16bitRGBBitmap(0, y0, songTextPx, DISPLAY_WIDTH, rows);
  songTextShown = true;
  songTextShownRows = rows;
  songTextShownPos = pos;
  Serial.printf("Song text: %u rows, style %u, %s\n", rows, style, pos == 1 ? "top" : "bottom");
}

// ---- BLE_PROTOCOL 1.37 words overlay (panel only; imageBuffer and the SD copy never change) ----
static inline uint16_t st2Lerp(uint16_t a, uint16_t b, int w) {  // w 0..256: a -> b, RGB565 channels
  const int ar = a >> 11, ag = (a >> 5) & 63, ab = a & 31;
  const int br = b >> 11, bgc = (b >> 5) & 63, bb = b & 31;
  const int r = ar + (((br - ar) * w) >> 8);
  const int g = ag + (((bgc - ag) * w) >> 8);
  const int bl = ab + (((bb - ab) * w) >> 8);
  return (uint16_t)((r << 11) | (g << 5) | bl);
}
static inline uint16_t st2Rgb(const uint8_t* c) { return (uint16_t)(((c[0] >> 3) << 11) | ((c[1] >> 2) << 5) | (c[2] >> 3)); }

struct St2Layer { const uint16_t* base; int y0, rows; };
static inline const uint16_t* st2Row(const St2Layer& L, int y) {
  return (L.base && y >= L.y0 && y < L.y0 + L.rows) ? L.base + (y - L.y0) * DISPLAY_WIDTH
                                                      : imageBuffer + y * DISPLAY_WIDTH;
}
static inline int st2PlaceY0(uint8_t place, int rows) {
  return place == 0 ? DISPLAY_HEIGHT - rows : place == 2 ? (DISPLAY_HEIGHT - rows) / 2 : 0;
}

// Composed layer: word pixel ? fg : art pulled dim% toward bg.
static void st2Build(const St2Hdr& h, const uint8_t* mask, uint16_t* out, int y0) {
  const uint16_t bg = st2Rgb(h.bg), fg = st2Rgb(h.fg);
  const int w = h.dim * 256 / 100;
  for (int r = 0; r < h.rows; r++) {
    const uint16_t* art = imageBuffer + (y0 + r) * DISPLAY_WIDTH;
    const uint8_t* m = mask + r * SONG_TEXT_ROW_BYTES;
    uint16_t* o = out + r * DISPLAY_WIDTH;
    for (int x = 0; x < DISPLAY_WIDTH; x++) o[x] = (m[x >> 3] & (0x80 >> (x & 7))) ? fg : st2Lerp(art[x], bg, w);
  }
}

// Draws from -> to over the rows either layer covers. Time-based (millis) with a smoothstep ease-in-out,
// paced to about fadeMs/35 frames (8..40); only the affected rows go to the panel. Blocks for at most
// fadeMs plus one frame; delay(1) between frames lets the BLE/idle tasks run. fade off = at once.
static void st2Morph(const St2Layer& from, const St2Layer& to, uint16_t fadeMs, bool fade) {
  int ya = DISPLAY_HEIGHT, yb = 0;
  if (from.base && from.rows) { ya = min(ya, from.y0); yb = max(yb, from.y0 + from.rows); }
  if (to.base && to.rows) { ya = min(ya, to.y0); yb = max(yb, to.y0 + to.rows); }
  if (yb <= ya) return;
  const int rows = yb - ya;
  const bool anim = fade && fadeMs > 0;
  int nFrames = fadeMs / 35;
  if (nFrames < 8) nFrames = 8;
  if (nFrames > 40) nFrames = 40;
  const uint32_t slot = anim ? (uint32_t)fadeMs / (uint32_t)nFrames : 0;
  const uint32_t t0 = millis();
  int frames = 0;
  for (;;) {
    int t = 256;
    if (anim) {
      const uint32_t el = millis() - t0;
      if (el < fadeMs) {
        // Ease-out (cubic): most of the change lands in the first moments, then it settles (owner, 2026-12-09:
        // "Aa button needs to display it faster"; was a smoothstep that started slowly). The app's copy matches.
        const uint32_t u = 1024u - el * 1024u / fadeMs;  // 1024..1
        t = 256 - (int)((uint64_t)u * u * u >> 22);       // 1 - u^3, 0..256
        if (t > 255) t = 255;
        if (t < 0) t = 0;
      }
    }
    for (int r = 0; r < rows; r++) {
      const uint16_t* a = st2Row(from, ya + r);
      const uint16_t* b = st2Row(to, ya + r);
      uint16_t* o = st2Frame + r * DISPLAY_WIDTH;
      if (t >= 256) memcpy(o, b, DISPLAY_WIDTH * 2);
      else for (int x = 0; x < DISPLAY_WIDTH; x++) o[x] = a[x] == b[x] ? a[x] : st2Lerp(a[x], b[x], t);
    }
    gfx->drawPixel(0, ya, st2Frame[0]);  // panel-window resync, see runTransition
    gfx->draw16bitRGBBitmap(0, ya, st2Frame, DISPLAY_WIDTH, rows);
    frames++;
    if (t >= 256) break;
    // Pace: wait for this frame's slot (never past the end of the fade), yielding to other tasks.
    const uint32_t next = t0 + (uint32_t)frames * slot;
    // The status LED keeps animating through the fade (2026-12-11: the words now fade in while the green light runs).
    while ((int32_t)(millis() - next) < 0 && millis() - t0 < fadeMs) { ledUpdate(); delay(1); }
    ledUpdate();
    yield();
  }
}

// Words that arrive WITH their cover (HOLD, BLE 1.37): composed into a full picture (clean art + words) so the
// cover's own transition ends on it. imageBuffer stays the clean artwork (SD save, restore, cache).
static uint16_t* st2ComposeHeld(const uint8_t* key) {
  // Owner, 2026-12-09: the words come once the green light is done, never with the cover. The held words wait for
  // the cover (st2CoverJustDrawn), then for the green to end (st2TimedTick). Kept for reference: composing them.
  (void)key;
  return nullptr;
  if (!st2Ready || !st2Full || !st2HeldValid) return nullptr;
  if (memcmp(key, st2HeldHdr.tag, 4) != 0) return nullptr;  // other cover: st2CoverJustDrawn drops it
  const int rows = st2HeldHdr.rows, y0 = st2PlaceY0(st2HeldHdr.place, rows);
  if (rows <= 0 || rows > DISPLAY_HEIGHT || y0 < 0) return nullptr;
  memcpy(st2Full, imageBuffer, IMAGE_SIZE);
  st2Build(st2HeldHdr, st2HeldMask, st2Full + y0 * DISPLAY_WIDTH, y0);
  return st2Full;
}

// After that picture was drawn: the words are up, record them so a later change fades from imageBuffer.
static void st2CommitHeld() {
  const St2Hdr& h = st2HeldHdr;
  const int rows = h.rows, y0 = st2PlaceY0(h.place, rows);
  memcpy(st2Buf[st2Cur ^ 1], st2Full + y0 * DISPLAY_WIDTH, (size_t)rows * DISPLAY_WIDTH * 2);
  st2Cur ^= 1;
  st2HeldValid = false;
  st2Shown = true;
  st2ShownY0 = y0;
  st2ShownRows = rows;
  st2ShownFadeMs = h.fadeMs;
  st2ShownFade = (h.flags & 2) != 0;
  Serial.printf("Song text 1.37: %d rows, place %u, dim %u, with the cover\n", rows, h.place, h.dim);
}

static void st2Remove(bool fade) {
  if (!st2Shown) return;
  st2Shown = false;
  if (!shownSongKeyValid) return;
  St2Layer from{st2Buf[st2Cur], st2ShownY0, st2ShownRows};
  St2Layer to{nullptr, 0, 0};
  st2Morph(from, to, st2ShownFadeMs, fade && st2ShownFade);
  Serial.println("Song text 1.37: off");
}

static void st2Show(const St2Hdr& h, const uint8_t* mask) {
  if (songTextShown) songTextRestore();  // a 1.36 band is up: take it away first
  // BLE_PROTOCOL 1.41: the words start now; the app fades its copy in on this, not on a guess (owner, 2026-12-09:
  // the words sometimes came on the phone first; "no margin"). Sent before the fade, which blocks loop().
  if (deviceConnected && pMsgChar) {
    pMsgChar->setValue("WORDS");
    bleNotify(pMsgChar);
  }
  const int rows = h.rows, y0 = st2PlaceY0(h.place, rows);
  uint16_t* nb = st2Buf[st2Cur ^ 1];
  st2Build(h, mask, nb, y0);
  St2Layer from{st2Shown ? st2Buf[st2Cur] : nullptr, st2ShownY0, st2ShownRows};
  St2Layer to{nb, y0, rows};
  st2Morph(from, to, h.fadeMs, (h.flags & 2) != 0);
  st2Cur ^= 1;
  st2Shown = true;
  st2ShownY0 = y0;
  st2ShownRows = rows;
  st2ShownFadeMs = h.fadeMs;
  st2ShownFade = (h.flags & 2) != 0;
  Serial.printf("Song text 1.37: %d rows, place %u, dim %u%s\n", rows, h.place, h.dim, st2ShownFade ? ", fade" : "");
}

static inline bool st2CoverOn(const uint8_t* tag) {
  return shownSongKeyValid && memcmp(tag, shownSongKey, 4) == 0;
}

// A complete 1.37 message arrived (loop only).
static void st2Apply() {
  const St2Hdr h = st2RxHdr;
  if (h.total == 0) {  // take the shown words away, drop the held and timed ones
    st2HeldValid = false;
    tmValid = false;
    tmHideDue = false;
    // Fade out at the speed set now (owner, 2026-12-09: a Slow fade applies to Aa off too), not the one the
    // words came in with.
    if (h.fadeMs > 0) st2ShownFadeMs = h.fadeMs;
    st2Remove(true);
    return;
  }
  if (h.timed) {
    // The same words again (a seek, pause or settings change) keep their start; new words get a new one.
    const bool same = tmValid && memcmp(tmHdr.tag, h.tag, 4) == 0 && tmHdr.total == h.total &&
                      memcmp(tmMask, st2RxMask, h.total) == 0;
    st2HeldValid = false;
    tmHdr = h;
    memcpy(tmMask, st2RxMask, h.total);
    tmValid = true;
    if (!same) tmStartDue = (h.flags & 1) && st2CoverOn(h.tag);
    if (!same && tmStartDue) tmStartAt = millis() + h.delayMs;
    tmEndDue = (h.flags & 4) != 0;
    tmEndAt = millis() + h.endInMs;
    Serial.printf("Song text 1.38: timed, hold %u ms%s, end in %lu ms\n", h.holdMs, (h.flags & 1) ? ", start" : "",
                  (h.flags & 4) ? (unsigned long)h.endInMs : 0UL);
    return;
  }
  tmValid = false;  // words that stay replace timed ones
  tmHideDue = false;
  if (st2CoverOn(h.tag)) {  // the cover is on screen (its green light running or done): the words fade in now
    st2HeldValid = false;
    st2AfterGreen = false;
    st2Show(h, st2RxMask);
  } else if (h.flags & 1) {  // HOLD: wait for the cover with this tag
    st2HeldHdr = h;
    memcpy(st2HeldMask, st2RxMask, h.total);
    st2HeldValid = true;
    Serial.println("Song text 1.37: held for its cover");
  } else {
    Serial.println("Song text 1.37: not the cover on screen, ignored");
  }
}

// A song cover was just drawn (loop only): show the held words if they are its own, else they are stale.
static void st2CoverJustDrawn() {
  tmHideDue = false;
  if (tmValid) {  // 1.38: the start delay counts from the cover being fully on screen
    if (st2CoverOn(tmHdr.tag)) {
      tmStartDue = (tmHdr.flags & 1) != 0;
      tmStartAt = millis() + tmHdr.delayMs;
    } else {
      tmValid = false;
    }
  }
  if (!st2HeldValid) return;
  if (st2CoverOn(st2HeldHdr.tag)) {
    st2AfterGreen = true;  // shown by st2TimedTick as the green light starts
  } else {
    st2HeldValid = false;
    Serial.println("Song text 1.37: held words dropped (other cover)");
  }
}

// 1.38: shows and removes the timed words (loop only).
static void st2TimedTick() {
  // Words that stay (Aa) for a cover just drawn start fading in as the green light starts (owner, 2026-12-11: "once
  // green light starts thats when it should start fading the song details in"; was: after the green had finished).
  // The cover is drawn and green set in the same pass, so they start together.
  if (st2AfterGreen) {
    st2AfterGreen = false;
    if (st2HeldValid && st2CoverOn(st2HeldHdr.tag)) {
      st2HeldValid = false;
      st2Show(st2HeldHdr, st2HeldMask);
    }
  }
  if (tmHideDue && (int32_t)(millis() - tmHideAt) >= 0) {
    tmHideDue = false;
    st2Remove(true);
  }
  if (!tmValid || !st2CoverOn(tmHdr.tag)) return;
  bool due = false;
  // Start-of-song words start with the green light (owner, 2026-12-11; until then they waited for it to finish).
  // The app's delay is 0 since then; an older app's 1300 ms still works, it only starts later.
  if (tmStartDue && (int32_t)(millis() - tmStartAt) >= 0) { tmStartDue = false; due = true; }
  if (tmEndDue && (int32_t)(millis() - tmEndAt) >= 0) { tmEndDue = false; due = true; }
  if (!due) return;
  st2Show(tmHdr, tmMask);
  tmHideAt = millis() + tmHdr.holdMs;  // counted from the end of the fade-in
  tmHideDue = true;
}

static void animNotifyLoop(bool start) {
  if (start) songTextForget();  // a GIF is on the panel now
  const unsigned long now = millis();
  const unsigned long loopMs = (!start && animLoopStartAt) ? now - animLoopStartAt : 0;
  animLoopStartAt = now;
  if (!deviceConnected || !pMsgChar || !appOnScreen) return;  // only while the app is on screen (1.35)
  char msg[32];
  snprintf(msg, sizeof(msg), "ANIM_LOOP:%lu", loopMs);
  pMsgChar->setValue(msg);
  bleNotify(pMsgChar);
}

// Next frame when it is due. Plain full-frame draws (~23 ms at 40 MHz SPI); BLE keeps receiving meanwhile.
static void animTick() {
  if (!animActive || !deviceConnected || imageTransferComplete || cacheCheckPending) return;
  // A streamed GIF (1.31) decodes from its JPEGs, which a new GIF arriving overwrites: hold the frame shown.
  if (animStream && animJpegsClobbered) return;
  const unsigned long now = millis();
  if ((long)(now - animNextAt) < 0) return;
  animIndex = (uint16_t)((animIndex + 1) % anim.count);
  animRenderFrame(animIndex);
  gfx->draw16bitRGBBitmap(0, 0, imageBuffer, DISPLAY_WIDTH, DISPLAY_HEIGHT);
  if (animIndex == 0) animNotifyLoop(false);
  // Keep the GIF's own pace, but never try to catch up after a stall (a transition, an SD save).
  animNextAt += animDelayMs(animIndex);
  if ((long)(now - animNextAt) > 0) animNextAt = now + animDelayMs(animIndex);
  // A JPEG GIF's first loop: use the wait for the next frame to decode one ahead (~10-15 ms at 120 px).
  // A streamed one (1.31) always decodes the next frame now (~20-90 ms at 240 px), whatever the wait.
  if (animStream || (long)(animNextAt - millis()) > 30) animDecodeAhead();
}

// ---- 1.25-1.28 GIF start + 1.28 SD GIF cache. loop() only. ----

// animPacked holds a whole GIF body (`a`, `bodyBytes`): makes frames ready (inflate, or JPEG frame 0), draws
// frame 0 with a transition and starts it looping. False (nothing drawn) if the body is bad.
static bool animStartFromPacked(const AnimHeader& a, size_t bodyBytes, String* transitionName) {
  animStop();
  animValid = false;  // animFrames is overwritten now; only a clean prepare makes it replayable again
  animHeldKeyValid = false;
  unsigned long prepStart = millis();
  size_t outBytes = 0;
  bool ok;
  animLazy = false;
  animDelta = false;
  animStream = false;
  animSlotFrame = -1;
  if (a.format == IMAGE_FORMAT_JPEG || a.format == IMAGE_FORMAT_JPEG_DELTA) {
    anim = a;  // animEnsureFrame reads it
    ok = prepareJpegAnimation(animPacked, bodyBytes, a, animFrames);
    Serial.printf("BLE: Animation %u JPEG frames%s (%u bytes), frame 0 ready in %lums (%s); the rest decode as it plays\n",
                  (unsigned)a.count, animDelta ? " (delta)" : "", (unsigned)bodyBytes, millis() - prepStart,
                  ok ? "ok" : "FAILED");
  } else {
    ok = inflateInto(animPacked, bodyBytes, animFrames, a.rawBytes, &outBytes);
    for (uint16_t i = 0; i < a.count && i < ANIM_MAX_FRAMES; i++) animFrameReady[i] = true;
    Serial.printf("BLE: Animation inflated %u -> %u bytes in %lums (%s)\n", (unsigned)bodyBytes,
                  (unsigned)outBytes, millis() - prepStart, ok ? "ok" : "FAILED");
  }
  if (!ok) return false;
  anim = a;
  animValid = true;
  // Each frame's LED colour, once (~2,000 samples a frame). JPEG GIFs get theirs as each frame decodes.
  if (a.format == IMAGE_FORMAT_DEFLATE) {
    const size_t px = (size_t)a.side * a.side;
    const uint16_t* frames0 = (const uint16_t*)(animFrames + (size_t)a.count * 2);
    for (uint16_t i = 0; i < a.count; i++) animFrameRGB[i] = frameGlowColour(frames0 + (size_t)i * px, px);
  }
  animIndex = 0;
  animRenderFrame(0);
  showingStartupScreen = false;
  unsigned long displayStart = millis();
  *transitionName = drawImageWithTransitionChoice(imageBuffer, DISPLAY_WIDTH, DISPLAY_HEIGHT,
                                                  TRANSITION_DISPLAY_ONLY, /*quick=*/false);
  ledSetMode(LED_DONE);
  notifyDrawn();
  animActive = true;
  animNextAt = millis() + animDelayMs(0);
  animNotifyLoop(true);
  Serial.printf("⚡ Animation: %u frames, %s draw %lums\n", (unsigned)a.count, transitionName->c_str(),
                millis() - displayStart);
  return true;
}

static String gifCachePath(const uint8_t* key) {
  char name[48];
  char* p = name + snprintf(name, sizeof(name), ANIM_CACHE_DIR "/");
  for (int i = 0; i < 16; i++) p += sprintf(p, "%02x", key[i]);
  strcpy(p, ".anm");
  return String(name);
}


// The GIF being written to SD, a chunk at a time (animSaveStep), so the GIF on screen keeps its pace.
// File: the 16-byte "ANIM" header, the body exactly as it came over BLE, CRC32 of the body (u32 LE).
#define ANIM_SAVE_TMP ANIM_CACHE_DIR "/save.tmp"
#define ANIM_SAVE_CHUNK 8192
static File animSaveFile;
static bool animSaving = false;
static size_t animSaveAt = 0, animSaveLen = 0;
static uint32_t animSaveCrc = 0, animSaveGen = 0;
static uint8_t animSavingKey[16];

static void animSaveAbort() {
  if (!animSaving) return;
  animSaving = false;
  animSaveFile.close();
  SD.remove(ANIM_SAVE_TMP);
  Serial.println("GIF cache: save stopped");
}

// Paths of the GIF cache's files (never the temp file).
static std::vector<String> gifCacheFiles() {
  std::vector<String> paths;
  File root = SD.open(ANIM_CACHE_DIR);
  if (!root || !root.isDirectory()) {
    if (root) root.close();
    return paths;
  }
  for (;;) {
    bool isDir = false;
    String path = root.getNextFileName(&isDir);
    if (path.length() == 0) break;
    if (isDir) continue;
    if (!path.startsWith("/")) path = String(ANIM_CACHE_DIR "/") + path;
    if (path.endsWith(".anm")) paths.push_back(path);
  }
  root.close();
  return paths;
}

void clearGifCache() {
  animSaveAbort();
  uint32_t removed = 0;
  for (const String& path : gifCacheFiles()) {
    if (SD.remove(path)) removed++;
  }
  animHeldKeyValid = false;
  Serial.printf("GIF cache cleared: %lu files\n", (unsigned long)removed);
}

static void animSaveBegin(const uint8_t* key, const AnimHeader& a, size_t bodyBytes) {
  animSaveAbort();
  if (!SD.exists(ANIM_CACHE_DIR)) SD.mkdir(ANIM_CACHE_DIR);
  if (SD.exists(gifCachePath(key))) return;
  std::vector<String> files = gifCacheFiles();
  // Full: drop whichever the card lists first (no clock for "oldest"; the app resends a dropped one).
  for (size_t i = 0; i + ANIM_CACHE_MAX_FILES <= files.size(); i++) SD.remove(files[i]);
  animSaveFile = SD.open(ANIM_SAVE_TMP, FILE_WRITE);
  if (!animSaveFile) {
    Serial.println("GIF cache: could not open the temp file");
    return;
  }
  uint8_t h[ANIM_HEADER_LEN];
  const uint32_t magic = ANIM_MAGIC;
  memcpy(h, &magic, 4);
  h[4] = a.format;
  h[5] = (uint8_t)a.side;
  h[6] = (uint8_t)(a.count & 0xFF);
  h[7] = (uint8_t)(a.count >> 8);
  memcpy(h + 8, &a.rawBytes, 4);
  memcpy(h + 12, &a.packedBytes, 4);
  if (animSaveFile.write(h, sizeof(h)) != sizeof(h)) {
    animSaveFile.close();
    SD.remove(ANIM_SAVE_TMP);
    return;
  }
  animSaving = true;
  animSaveAt = 0;
  animSaveLen = bodyBytes;
  animSaveCrc = 0xFFFFFFFFu;
  animSaveGen = animPackedGen;
  memcpy(animSavingKey, key, 16);
  Serial.printf("GIF cache: saving %u bytes\n", (unsigned)bodyBytes);
}

// One chunk of the GIF save, when the board has a moment (not just before a GIF frame is due).
static void animSaveStep() {
  if (!animSaving) return;
  if (animPackedGen != animSaveGen) {  // a new GIF is overwriting the bytes being saved
    animSaveAbort();
    return;
  }
  if (imageTransferComplete || cacheCheckPending || animCacheQueryPending) return;
  if (animActive && (long)(animNextAt - millis()) < 15) return;
  const size_t n = min((size_t)ANIM_SAVE_CHUNK, animSaveLen - animSaveAt);
  if (n > 0) {
    if (animSaveFile.write(animPacked + animSaveAt, n) != n) {
      Serial.println("GIF cache: write failed");
      animSaveAbort();
      return;
    }
    animSaveCrc = crc32Update(animSaveCrc, animPacked + animSaveAt, n);
    animSaveAt += n;
    if (animSaveAt < animSaveLen) return;
  }
  const uint32_t crc = ~animSaveCrc;
  const bool wrote = animSaveFile.write((const uint8_t*)&crc, 4) == 4;
  animSaveFile.close();
  animSaving = false;
  const String path = gifCachePath(animSavingKey);
  if (!wrote || !SD.rename(ANIM_SAVE_TMP, path)) {
    SD.remove(ANIM_SAVE_TMP);
    Serial.println("GIF cache: could not finish the file");
    return;
  }
  Serial.printf("GIF cache: saved %s\n", path.c_str());
}

// Reads /gif/<key>.anm into animPacked. False (animPacked possibly overwritten) if missing or damaged.
static bool animLoadFromSD(const uint8_t* key, AnimHeader& a, size_t* bodyBytes) {
  const String path = gifCachePath(key);
  if (!SD.exists(path)) return false;
  File f = SD.open(path, FILE_READ);
  if (!f) return false;
  const size_t size = f.size();
  uint8_t h[ANIM_HEADER_LEN];
  bool ok = size > ANIM_HEADER_LEN + 4 && f.read(h, sizeof(h)) == sizeof(h) &&
            parseAnimHeader(std::string((const char*)h, sizeof(h)), a) &&
            size == ANIM_HEADER_LEN + (size_t)a.packedBytes + 4;
  if (ok) {
    animSaveAbort();
    animJpegsClobbered = true;
    animPackedGen++;
    animValid = false;
    animHeldKeyValid = false;
    ok = f.read(animPacked, a.packedBytes) == a.packedBytes;
    uint32_t crc = 0;
    ok = ok && f.read((uint8_t*)&crc, 4) == 4 && crc == computeCRC32(animPacked, a.packedBytes);
  }
  f.close();
  if (!ok) {
    Serial.printf("GIF cache: %s damaged, removing it\n", path.c_str());
    SD.remove(path);
    return false;
  }
  *bodyBytes = a.packedBytes;
  return true;
}

// Connected with no cover up: the logo (boot screen) stays while the phone sends the song, and "play
// something" shows only if nothing has come after READY_SCREEN_DELAY_MS (owner, 2026-12-06: show a screen
// "only if it's actually in that state"). The app mirrors the logo until the board draws.
#define READY_SCREEN_DELAY_MS 1500
static bool readyScreenDue = false;
static unsigned long readyScreenAt = 0;

static void readyScreenStep() {
  if (!readyScreenDue) return;
  if (!deviceConnected || panelShowsImage) { readyScreenDue = false; return; }
  if ((long)(millis() - readyScreenAt) < 0) return;
  // A cover on its way: wait for it (it draws itself); check again shortly in case it is abandoned.
  if (imageState != WAITING_FOR_SIZE || cacheCheckPending || imageTransferComplete) {
    readyScreenAt = millis() + 1000;
    return;
  }
  readyScreenDue = false;
  showReadyScreen();
}

static void boxNotify(const char* text) {
  if (!deviceConnected || !pMsgChar) return;
  pMsgChar->setValue(text);
  bleNotify(pMsgChar);
}

// 1.39, loop() only: the code screen, the owner, and a firmware update.
static void boxManageStep() {
  if (pairCodePending) {
    pairCodePending = false;
    readyScreenDue = false;
    showPairingScreen();
  }
  if (pairDonePending) {
    pairDonePending = false;
    if (boardScreen == BOARD_SCREEN_PAIRING) {
      showBootScreen();
      readyScreenDue = true;
      readyScreenAt = millis() + READY_SCREEN_DELAY_MS;
    }
  }
  if (ownerSavePending) {
    ownerSavePending = false;
    Preferences prefs;
    if (prefs.begin("pair", false)) {
      prefs.putString("owner", ownerId);
      prefs.end();
    }
    Serial.println("BLE: this phone is now the owner");
  }
  if (ownerForgetPending) {
    ownerForgetPending = false;
    Preferences prefs;
    if (prefs.begin("pair", false)) {
      prefs.clear();
      prefs.end();
    }
    ownerId[0] = 0;
    NimBLEDevice::deleteAllBonds();
    if (deviceConnected) pServer->disconnect(peerConnHandle);
    Serial.println("BLE: owner forgotten");
  }
  if (!deviceConnected && fwBuf && !fwCommitPending) {  // the phone went away mid-send
    if (fwFlashing) Update.abort();  // the spare slot is half written; the boot slot never changed
    fwFlashing = false;
    fwDropBuffer();
    if (animSacrificed) ESP.restart();
  }
  // Three crash resets in a row and the box goes back to the other firmware slot; stable for 30 s clears the count.
  if (bootCrashes && millis() > 30000) {
    bootCrashes = 0;
    Preferences prefs;
    if (prefs.begin("boot", false)) { prefs.putUChar("n", 0); prefs.end(); }
  }
  if (deviceConnected && !linkAuthed && millis() - linkConnectedAt > AUTH_TIMEOUT_MS) {
    linkConnectedAt = millis();
    pServer->disconnect(peerConnHandle);
    Serial.println("BLE: not paired in time, dropped");
  }

  if (fwBeginPending) {
    fwBeginPending = false;
    if (fwFlashing) Update.abort();  // a new start replaces an unfinished one
    fwFlashing = false;
    fwFlashed = 0;
    fwDropBuffer();
    if (fwShaOn) { mbedtls_sha256_free(&fwSha); fwShaOn = false; }
    const uint32_t reqSize = fwReqSize;
    memcpy(fwMd5, fwReqMd5, 16);
    fwBuild = fwReqBuild;
    memcpy(fwSig, fwReqSig, 64);
    // 1.44: unsigned and older updates are refused before anything is allocated or erased.
    const char* refuse = !fwReqSigned ? "FW:error:unsigned"
                       : (fwBuild < (uint32_t)FW_BUILD ? "FW:error:old" : nullptr);
    uint8_t* nb = nullptr;
    // Audit 2026-12-11: never take the GIF store while a GIF is arriving into it (the Bluetooth task copies there).
    const bool gifArriving = imageState != WAITING_FOR_SIZE && rxAnim;
    if (refuse) {
      boxNotify(refuse);
      Serial.println(refuse);
    } else if (reqSize > 0 && reqSize <= FW_MAX_BYTES) {
      nb = (uint8_t*)ps_malloc(reqSize);
      if (!nb && animPacked && !gifArriving) {  // the GIF store is the one big block: give it up (restart after a failure)
        animActive = false;
        animPackedGen++;
        free(animPacked);
        animPacked = nullptr;
        animPackedCap = 0;
        animSacrificed = true;
        nb = (uint8_t*)ps_malloc(reqSize);
      }
    }
    if (refuse) {
      // nothing started
    } else if (nb && !Update.begin(reqSize)) {  // 1.43: the spare slot is opened now, written as pieces arrive
      free(nb);
      nb = nullptr;
      boxNotify("FW:error:space");
    } else if (nb) {
      portENTER_CRITICAL(&fwMux);  // publish buffer and size together: pieces are taken from here on
      fwBuf = nb;
      fwSize = reqSize;
      fwGot = 0;
      fwBad = false;
      portEXIT_CRITICAL(&fwMux);
      mbedtls_sha256_init(&fwSha);
      mbedtls_sha256_starts(&fwSha, 0);
      fwShaOn = true;
      fwFlashing = true;
      char hex[33];
      for (int i = 0; i < 16; i++) snprintf(hex + i * 2, 3, "%02x", fwMd5[i]);
      Update.setMD5(hex);  // end() refuses the image if the written bytes do not match
      showUpdatingScreen();
      boxNotify("FW:ready");
      Serial.printf("Update: receiving %lu bytes\n", (unsigned long)fwSize);
    } else {
      boxNotify("FW:error:memory");
    }
  }
  // 1.43: write what has arrived so far, a sector at a time.
  if (fwFlashing && fwBuf && !fwBad && !fwCommitPending) {
    for (int k = 0; k < FW_FLASH_PER_PASS && fwGot - fwFlashed >= FW_FLASH_STEP; k++) {
      if (Update.write(fwBuf + fwFlashed, FW_FLASH_STEP) != FW_FLASH_STEP) { fwBad = true; break; }
      if (fwShaOn) mbedtls_sha256_update(&fwSha, fwBuf + fwFlashed, FW_FLASH_STEP);
      fwFlashed += FW_FLASH_STEP;
    }
  }
  if (fwCommitPending) {
    fwCommitPending = false;
    // Pieces sent over L2CAP may still be in the channel when the commit (GATT) arrives: give them 5 s.
    for (unsigned long t0 = millis(); fwBuf && !fwBad && fwGot < fwSize && deviceConnected && millis() - t0 < 5000;) {
      delay(10);
    }
    const char* err = nullptr;
    if (!fwBuf || fwBad || fwGot != fwSize || !fwFlashing) {
      err = "FW:error:incomplete";
    } else {
      const uint32_t rest = fwSize - fwFlashed;
      if (Update.write(fwBuf + fwFlashed, rest) != rest) {
        err = "FW:error:verify";
      } else {
        // 1.44: the signature is checked over exactly the bytes written, before end() switches the boot slot.
        uint8_t digest[32];
        bool shaOk = fwShaOn;
        if (shaOk) {
          mbedtls_sha256_update(&fwSha, fwBuf + fwFlashed, rest);
          mbedtls_sha256_finish(&fwSha, digest);
        }
        if (!shaOk || !fwSignatureOk(fwBuild, fwSize, digest, fwSig)) err = "FW:error:signature";
        else if (!Update.end(true)) err = "FW:error:verify";
      }
    }
    if (err && fwFlashing) Update.abort();
    if (fwShaOn) { mbedtls_sha256_free(&fwSha); fwShaOn = false; }
    fwFlashing = false;
    fwFlashed = 0;
    Serial.println(err ? err : "Update: written, restarting");
    boxNotify(err ? err : "FW:ok");
    fwDropBuffer();  // 3 MB of PSRAM: never keep it after an attempt
    if (!err || animSacrificed) {
      delay(800);  // let the notify out
      ESP.restart();
    }
    showBootScreen();
  }
}

void loop() {
  serialCommandStep();  // `bench`: time every transition on the panel (2026-12-11)
  ledPoll();
  boxManageStep();
  waitingScreenFlashStep();  // searching: the screen's blue squares flash with the LED
  updatingScreenStep(fwGot, fwSize);  // firmware coming in: orange flash and percentage
  readyScreenStep();

  // BLE_PROTOCOL 1.29: "RX:<bytes>" on Message every RX_CREDIT_STEP bytes of a transfer. A notify wakes an iOS
  // app in the background, and only then can it queue more writes without response; without these it fell
  // back to one write with response per round trip, ~8 KB/s (owner's serial log, 2026-12-04; 46 KB/s with the
  // app open). Sent from here, never from the image callback (the NimBLE host task stack).
  {
    static uint32_t creditSeq = 0, lastCredit = 0;
    const uint32_t seq = rxTransferSeq;
    if (seq != creditSeq) {
      creditSeq = seq;
      lastCredit = 0;
    }
    const uint32_t got = receivedBytes;
    if (imageState == RECEIVING_DATA && deviceConnected && pMsgChar && got >= lastCredit + RX_CREDIT_STEP) {
      lastCredit = got - got % RX_CREDIT_STEP;
      char msg[20];
      snprintf(msg, sizeof(msg), "RX:%lu", (unsigned long)got);
      pMsgChar->setValue(msg);
      bleNotify(pMsgChar);
    }
  }

  // BLE_PROTOCOL 1.33: board screen theme from the app. Saved to NVS; the board screen (never a cover or a
  // GIF) is redrawn in the new colours.
  if (screenThemePending) {
    screenThemePending = false;
    const bool day = screenThemeRequested == 1;
    if (day != screenDay) {
      screenDay = day;
      Preferences prefs;
      if (prefs.begin("screen", false)) {
        prefs.putUChar("day", day ? 1 : 0);
        prefs.end();
      }
      Serial.printf("Screen theme: %s\n", day ? "day" : "night");
      if (!panelShowsImage && !animActive) redrawBoardScreen();
    }
  }

  if (phyUpdatePending) {
    phyUpdatePending = false;
    // 1 = LE 1M, 2 = LE 2M, 3 = Coded
    Serial.printf("BLE: PHY tx=%uM rx=%uM (status %u)\n", (unsigned)phyTx, (unsigned)phyRx, (unsigned)phyStatus);
    if (phyStatus == 0) linkPhy = phyTx;
    publishLink();
  }

  {
    static uint32_t dropsLogged = 0;
    const uint32_t drops = bleNotifyDrops;
    if (drops != dropsLogged) {
      dropsLogged = drops;
      Serial.printf("BLE: WARNING %lu notifies dropped (no free buffer)\n", (unsigned long)drops);
    }
  }

  if (l2capEventPending) {
    l2capEventPending = false;
    if (l2capBroken) {
      Serial.println("BLE: ERROR L2CAP record framing lost; ignoring the channel until it reopens");
      if (deviceConnected && pMsgChar) {
        pMsgChar->setValue("L2CAP:error");  // BLE_PROTOCOL 1.30: the app closes the channel, uses GATT
        bleNotify(pMsgChar);
      }
    } else {
      Serial.printf("BLE: L2CAP channel %s (peer MTU %u)\n", l2capOpen ? "open" : "closed", (unsigned)l2capPeerMtu);
    }
  }

  // BLE_PROTOCOL 1.32: set the clock from the phone (SD file dates come from it).
  if (clockPending) {
    clockPending = false;
    const int32_t off = clockOffsetSec;
    if (clockUnix > 1700000000u && off > -16 * 3600 && off < 16 * 3600) {
      struct timeval tv = {(time_t)clockUnix, 0};
      settimeofday(&tv, nullptr);
      // POSIX TZ counts hours west of UTC, so the sign flips: UTC-05:00 (New York) is "LOC+05:00".
      const int32_t a = off < 0 ? -off : off;
      char tz[24];
      snprintf(tz, sizeof(tz), "LOC%c%02ld:%02ld", off > 0 ? '-' : '+', (long)(a / 3600), (long)((a % 3600) / 60));
      setenv("TZ", tz, 1);
      tzset();
      time_t now = time(nullptr);
      struct tm lt;
      localtime_r(&now, &lt);
      char when[32];
      strftime(when, sizeof(when), "%Y-%m-%d %H:%M:%S", &lt);
      Serial.printf("Clock: set from the phone, %s (UTC%+ld min)\n", when, (long)(off / 60));
    } else {
      Serial.printf("Clock: ignored a bad time from the phone (%lu, offset %ld)\n", (unsigned long)clockUnix, (long)off);
    }
  }

  if (mtuUpdatePending) {
    mtuUpdatePending = false;
    Serial.printf("BLE: MTU now %u bytes\n", (unsigned)mtuUpdated);
    linkMtu = mtuUpdated;
    publishLink();
  }

  if (dleUpdatePending) {
    dleUpdatePending = false;
    Serial.printf("BLE: Data length tx=%u rx=%u bytes (status %u)\n", (unsigned)dleTx, (unsigned)dleRx,
                  (unsigned)dleStatus);
    if (dleStatus == 0) linkDle = dleTx;
    publishLink();
  }

  if (connParamsPending) {
    connParamsPending = false;
    unsigned units = connIntervalUnits;
    Serial.printf("BLE: Connection interval %u.%02u ms (status %u)\n", (units * 125) / 100,
                  (units * 125) % 100, (unsigned)connParamsStatus);
    publishLink();
    // Refused, or iOS kept something slower than 15 ms: ask once for the compliant 15 ms.
    if (deviceConnected && peerAddrValid && !connIntervalFallbackSent &&
        (connParamsStatus != 0 || units > CONN_INT_SAFE)) {
      connIntervalFallbackSent = true;
      connFastRequestMs = millis();
      pServer->updateConnParams(peerConnHandle, CONN_INT_SAFE, CONN_INT_SAFE, 0, CONN_SUPERVISION_TIMEOUT);
      Serial.println("BLE: Falling back to 15 ms connection interval request");
    }
  }

  // iOS may slow the link later (e.g. with the app in the background), and the requests above go out only
  // around connecting. So whenever a transfer starts on a link slower than 15 ms, ask for 15 ms again
  // (at most every 5 s); the rest of the transfer, and the next ones, then run at the fast rate.
  {
    static ImageState lastImageState = WAITING_FOR_SIZE;
    const ImageState st = imageState;
    if (st == RECEIVING_DATA && lastImageState != RECEIVING_DATA && deviceConnected && peerAddrValid &&
        connIntervalUnits > CONN_INT_SAFE && millis() - connFastRequestMs > 5000) {
      connFastRequestMs = millis();
      pServer->updateConnParams(peerConnHandle, CONN_INT_SAFE, CONN_INT_SAFE, 0, CONN_SUPERVISION_TIMEOUT);
      Serial.printf("BLE: Transfer on a %u.%02u ms link: asking for 15 ms again\n",
                    (unsigned)(connIntervalUnits * 125) / 100, (unsigned)(connIntervalUnits * 125) % 100);
    }
    lastImageState = st;
  }

  // 1.36: the song's title / artist band. Waits while a new cover is about to be drawn.
  if (songTextPending && !imageTransferComplete && !cacheCheckPending) {
    songTextPending = false;
    songTextApply();
  }
  // 1.37: a complete words message, then the held slot after a song cover was drawn (message first, so one that
  // arrived with the cover goes direct and clears the slot).
  if (!imageTransferComplete && !cacheCheckPending) {
    if (st2Pending) {
      st2Pending = false;
      st2Apply();
    }
    if (st2CoverDrawn) {
      st2CoverDrawn = false;
      st2CoverJustDrawn();
    }
    st2TimedTick();
  }

  // BLE stats: number of /cache/*.bin files — sent to the phone app only (never drawn on this display)
  if (statsRequestPending) {
    statsRequestPending = false;
    // BLE_PROTOCOL 1.11: tells the app it may send deflate-compressed frames (10-byte header).
    // Sent before CACHE_COUNT, which the app awaits right after connecting.
    if (rxPacked && inflator) {
      pMsgChar->setValue("CAPS:deflate");
      bleNotify(pMsgChar);
    }
    // BLE_PROTOCOL 1.27: the board takes 10-byte headers with format 0x02 (JPEG; decoded + dithered here).
    if (rxPacked && jpegRGB && jpegWork) {
      pMsgChar->setValue("CAPS:jpeg");
      bleNotify(pMsgChar);
    }
    // BLE_PROTOCOL 1.12: the board understands the enabled-transitions mask and the 0xFD display-only
    // header byte, and announces TRANSITION:<name> after fresh draws too.
    pMsgChar->setValue("CAPS:transitions");
    bleNotify(pMsgChar);
    // BLE_PROTOCOL 1.36: the board paints the app's title / artist mask over the cover.
    if (songTextPx) {
      pMsgChar->setValue("CAPS:songtext");
      bleNotify(pMsgChar);
      // BLE_PROTOCOL 1.37: places, dim, colours, HOLD and FADE.
      if (st2Ready) {
        pMsgChar->setValue("CAPS:songtext2");
        bleNotify(pMsgChar);
        // BLE_PROTOCOL 1.38: timed words (start / end of the song).
        pMsgChar->setValue("CAPS:songtext3");
        bleNotify(pMsgChar);
        // BLE_PROTOCOL 1.41: "WORDS" goes out as the words start to appear.
        pMsgChar->setValue("CAPS:words");
        bleNotify(pMsgChar);
      }
    }
    // BLE_PROTOCOL 1.39: this firmware's build number; the app offers an update when it carries a newer one.
    {
      char fw[24];
      snprintf(fw, sizeof(fw), "CAPS:fw:%lu", (unsigned long)FW_BUILD);
      pMsgChar->setValue(fw);
      bleNotify(pMsgChar);
      // BLE_PROTOCOL 1.40: update pieces may come without a reply each.
      pMsgChar->setValue("CAPS:fwfast");
      bleNotify(pMsgChar);
      // BLE_PROTOCOL 1.43: update pieces may come over the L2CAP channel (record 0x03); flash is written as they arrive.
      pMsgChar->setValue("CAPS:fwl2cap");
      bleNotify(pMsgChar);
      // BLE_PROTOCOL 1.44: updates must be signed (89-byte begin); unsigned and older ones are refused.
      pMsgChar->setValue("CAPS:fwsig");
      bleNotify(pMsgChar);
    }
    // BLE_PROTOCOL 1.14: the board understands the transition-speeds write and appends the speed
    // to TRANSITION_START.
    pMsgChar->setValue("CAPS:speeds");
    bleNotify(pMsgChar);
    // BLE_PROTOCOL 1.15: transitions 52-116 exist, the mask is 128 bits and the speeds write may
    // carry 117 slots.
    pMsgChar->setValue("CAPS:t128");
    bleNotify(pMsgChar);
    // BLE_PROTOCOL 1.16: the board takes the one-shot next-draw transition write.
    pMsgChar->setValue("CAPS:next");
    bleNotify(pMsgChar);
    // BLE_PROTOCOL 1.17: the board takes the new-song cache check (orange LED).
    pMsgChar->setValue("CAPS:newsong");
    bleNotify(pMsgChar);
    // BLE_PROTOCOL 1.19: ffe6 takes [level, style, loading colour] (consumer / developer lights).
    pMsgChar->setValue("CAPS:lights");
    bleNotify(pMsgChar);
    // BLE_PROTOCOL 1.25: the board takes 16-byte "ANIM" headers (GIFs, kept in PSRAM).
    if (animFrames && animPacked) {
      pMsgChar->setValue("CAPS:anim");
      bleNotify(pMsgChar);
      // BLE_PROTOCOL 1.26: the last GIF can be shown again from memory (replay write).
      pMsgChar->setValue("CAPS:replay");
      bleNotify(pMsgChar);
      // BLE_PROTOCOL 1.27: "ANIM" headers may carry format 0x02 (JPEG frames, decoded + dithered here).
      if (jpegRGB && jpegWork) {
        pMsgChar->setValue("CAPS:animjpeg");
        bleNotify(pMsgChar);
        // BLE_PROTOCOL 1.28: delta GIFs (format 0x03) and the SD GIF cache (ANIM_CACHE_MAGIC).
        pMsgChar->setValue("CAPS:animdelta");
        bleNotify(pMsgChar);
        pMsgChar->setValue("CAPS:animcache");
        bleNotify(pMsgChar);
        // BLE_PROTOCOL 1.31: 240x240 JPEG GIFs up to ANIM_MAX_FRAMES frames, decoded as they play.
        if (animPackedCap >= ANIM_MAX_PACKED) {
          pMsgChar->setValue("CAPS:anim240");
          bleNotify(pMsgChar);
        }
      }
    }
    // BLE_PROTOCOL 1.29: "RX:<bytes>" progress notifies during transfers (wake a backgrounded app).
    pMsgChar->setValue("CAPS:rxcredit");
    bleNotify(pMsgChar);
    {
      char caps[24];
      snprintf(caps, sizeof(caps), "CAPS:l2cap:%u", (unsigned)L2CAP_PSM);  // BLE_PROTOCOL 1.30
      pMsgChar->setValue(caps);
      bleNotify(pMsgChar);
    }
    // BLE_PROTOCOL 1.33: the board takes the screen-theme write (day / night board screens).
    pMsgChar->setValue("CAPS:daynight");
    bleNotify(pMsgChar);
    publishLink();
    publishCacheCount();
    publishCacheStats();
  }

  if (clearCachePending) {
    clearCachePending = false;
    unsigned long clearStart = millis();
    clearCacheDirectory();
    clearGifCache();
    String msg = "CACHE_CLEARED";
    pMsgChar->setValue(msg.c_str());
    bleNotify(pMsgChar);
    publishCacheCount();
    unsigned long clearElapsed = millis() - clearStart;
    String timing = "CACHE_CLEAR_MS:" + String((unsigned long)clearElapsed);
    pMsgChar->setValue(timing.c_str());
    bleNotify(pMsgChar);
    Serial.println("BLE: CACHE_CLEARED");
  }

  // Handle cache check (triggered by lightweight callback)
  // This runs in main task with large stack - safe for SD card/display ops
  // A finished transfer still waiting for its final draw + SD save owns imageBuffer: a cache hit
  // here would load another image over it before it is saved. Leave the check pending; the
  // completion block below runs this iteration and the check runs on the next one.
  if (cacheCheckPending && !imageTransferComplete) {
    cacheCheckPending = false;

    Serial.println("Processing cache check request...");

    // If a previous BLE image was abandoned mid-chunk (e.g. app skipped tracks), clear receive
    // state before cache hit/miss so a late completion cannot fire for the abandoned frame.
    if (imageState == RECEIVING_DATA) {
      Serial.println("BLE: Cache check — clearing partial image receive state");
      imageState = WAITING_FOR_SIZE;
      receivedBytes = 0;
      expectedSize = 0;
      imageTransferComplete = false;
      completedImageBytes = 0;
      rxCompressed = false;
      rxAnim = false;
      pendingTransition = 0xFF;  // drop a cut-off prefetch's store-only marker
    }

    if (cacheProbeOnly) {
      // Prefetch probe: answer only. Never load or draw — the screen keeps the current song.
      cacheProbeOnly = false;
      bool have = isCached(currentCacheKey);
      Serial.printf("BLE: Prefetch probe — %s\n", have ? "already cached" : "not cached");
      uint8_t response = have ? 0x01 : 0x00;
      pCacheChar->setValue(&response, 1);
      bleNotify(pCacheChar);
    } else {

    animStop();  // a cover is coming (hit now, or a transfer after the miss)

    // 1.17 new-song check = (since 2026-11-23) a cover the app's queue prefetch saved ahead and never
    // drew: on a hit the LED flashes blue / orange while it draws; any other hit is blue. Nothing lights
    // before the board knows (the lookup is the in-memory index, well under 1 ms).
    const bool newSong = cacheCheckNewSong;
    cacheCheckNewSong = false;
    ledPreviewHold = false;  // a song is changing: the picker's preview gives way
    // Consumer: nothing until the board knows. A hit is green for the whole draw (owner, 2026-11-23:
    // cached covers load fast, no loading pulse); a miss starts the loading pulse with its reply.
    ledWasReceiving = false;

    // Check if image is cached
    unsigned long cacheCheckStart = millis();
    cacheHit = isCached(currentCacheKey);
    unsigned long cacheCheckMs = millis() - cacheCheckStart;
    Serial.printf("Cache lookup: %lums (hit=%d)\n", cacheCheckMs, cacheHit ? 1 : 0);

    if (cacheHit) {
      unsigned long totalStartTime = millis();
      Serial.println("BLE: Cache HIT");

      // Dark during the SD load (~0.1 s); blue / the flashes / consumer green start with
      // TRANSITION_START (ledApplyDrawStart), the moment the app's line changes too.
      ledSetMode(LED_OFF);
      ledAtDrawStart = newSong ? LED_BOTH : LED_CACHE;
      // Load and display cached image
      const unsigned long loadStart = millis();
      const bool loaded = loadFromCache(currentCacheKey);
      const unsigned long tLoad = millis() - loadStart;
      if (loaded) {
        // Hide startup screen when displaying image
        showingStartupScreen = false;

        // NOTE: No dither on ESP — cache files were written from phone-dithered RGB565 in the BLE
        // `imageTransferComplete` path (`saveToCache`), so SD matches what the phone sent.

        // Draw image with random transition
        unsigned long displayStart = millis();
        drawingNewSong = newSong;
        uint16_t* withWords = st2ComposeHeld(currentCacheKey);  // 1.37 HOLD words arrive with the cover
        String transitionName = drawImageWithTransitionChoice(withWords ? withWords : imageBuffer, DISPLAY_WIDTH,
                                                              DISPLAY_HEIGHT, pendingTransition);
        drawingNewSong = false;
        memcpy(shownSongKey, currentCacheKey, 16);  // 1.36: the app may put this song's title over it
        shownSongKeyValid = true;
        st2Shown = false;       // 1.37: the panel was redrawn whole, any words are gone
        if (withWords) st2CommitHeld();
        else st2CoverDrawn = true;   // a held message may be waiting for this cover
        unsigned long displayTime = millis() - displayStart;
        // Green and DRAWN the moment the cover is on screen (the app turns its line green on DRAWN).
        ledTakeAlbumColourFromPanel();
        ledSetMode(LED_DONE);
        notifyDrawn();

        unsigned long totalTime = millis() - totalStartTime;
        Serial.printf("⚡ Cache hit total: %lums (display: %lums)\n", totalTime, displayTime);
        String hitTiming = "CACHE_HIT_MS:" + String((unsigned long)totalTime);
        pMsgChar->setValue(hitTiming.c_str());
        bleNotify(pMsgChar);
        {
          char t[80];  // 1.42: the hit's board steps for the app's Live log
          snprintf(t, sizeof t, "TIMES:hit look=%lu,load=%lu,draw=%lu", cacheCheckMs, tLoad, displayTime);
          pMsgChar->setValue(t);
          bleNotify(pMsgChar);
        }

        // Send transition name FIRST (before cache response)
        // This ensures Python receives it before printing the cache hit message
        String transitionMsg = "TRANSITION:" + transitionName;
        pMsgChar->setValue(transitionMsg.c_str());
        bleNotify(pMsgChar);
        delay(10);  // Small delay to ensure message is sent before cache response

        // Authoritative cache-hit render confirmation for app-side reliability.
        pMsgChar->setValue("CACHE_RENDERED");
        bleNotify(pMsgChar);
        delay(5);

        // Notify CACHED response AFTER drawing completes
        // This prevents Python from sending new data while we're still drawing
        uint8_t response = 0x01;
        pCacheChar->setValue(&response, 1);
        bleNotify(pCacheChar);

        // Send SUCCESS message
        pMsgChar->setValue("SUCCESS");
        bleNotify(pMsgChar);
      } else {
        ledAtDrawStart = LED_OFF;
        Serial.println("ERROR: Cache load failed — reporting miss so the client sends fresh");
        // The client is waiting on the Cache characteristic, not the Image one; without this
        // reply it times out instead of falling back to a normal transfer.
        uint8_t response = 0x00;
        pCacheChar->setValue(&response, 1);
        bleNotify(pCacheChar);
        ledSetMode(LED_WAITING);  // orange with the miss reply; a fresh transfer follows
      }
    } else {
      Serial.println("BLE: Cache MISS");
      String missTiming = "CACHE_MISS_MS:" + String((unsigned long)cacheCheckMs);
      pMsgChar->setValue(missTiming.c_str());
      bleNotify(pMsgChar);

      // Notify: NEED (0x00)
      uint8_t response = 0x00;
      pCacheChar->setValue(&response, 1);
      bleNotify(pCacheChar);
      ledSetMode(LED_WAITING);  // orange with the reply, while the phone downloads + converts the cover
    }
    }  // not a probe
  }

  // 1.26: show the GIF still held in memory again (cover <-> GIF flip). Like a cache check it waits for a
  // finished transfer to be drawn first, and drops a partial one.
  if (animReplayPending && !imageTransferComplete && !cacheCheckPending) {
    animReplayPending = false;
    if (imageState == RECEIVING_DATA) {
      Serial.println("BLE: GIF replay — clearing partial image receive state");
      imageState = WAITING_FOR_SIZE;
      receivedBytes = 0;
      expectedSize = 0;
      completedImageBytes = 0;
      rxCompressed = false;
      rxAnim = false;
      pendingTransition = 0xFF;
    }
    ledPreviewHold = false;
    const bool held = animValid && !(animLazy && animJpegsClobbered) && anim.count == animReplayCount &&
                      anim.rawBytes == animReplayRaw && anim.packedBytes == animReplayPacked;
    Serial.printf("BLE: GIF replay — %s\n", held ? "held, showing it" : "not held, app will send it");
    if (held) {
      animStop();
      ledSetMode(LED_OFF);
      ledAtDrawStart = LED_CACHE;
      animIndex = 0;
      animRenderFrame(0);
      showingStartupScreen = false;
      String transitionName = drawImageWithTransitionChoice(imageBuffer, DISPLAY_WIDTH, DISPLAY_HEIGHT,
                                                            TRANSITION_DISPLAY_ONLY, /*quick=*/false);
      ledSetMode(LED_DONE);
      notifyDrawn();
      animActive = true;
      animNextAt = millis() + animDelayMs(0);
      animNotifyLoop(true);
      String msg = "TRANSITION:" + transitionName;
      pMsgChar->setValue(msg.c_str());
      bleNotify(pMsgChar);
      delay(5);
    }
    uint8_t response = held ? 0x01 : 0x00;
    pCacheChar->setValue(&response, 1);
    bleNotify(pCacheChar);
  }

  // 1.28: a GIF by key: from memory if it's the one held, else from the SD GIF cache; a miss arms the save
  // of the transfer the app sends next. Same ordering rules as a replay.
  if (animCacheQueryPending && !imageTransferComplete && !cacheCheckPending) {
    animCacheQueryPending = false;
    uint8_t key[16];
    memcpy(key, animCacheQueryKey, 16);
    if (imageState == RECEIVING_DATA) {
      Serial.println("BLE: GIF lookup — clearing partial image receive state");
      imageState = WAITING_FOR_SIZE;
      receivedBytes = 0;
      expectedSize = 0;
      completedImageBytes = 0;
      rxCompressed = false;
      rxAnim = false;
      pendingTransition = 0xFF;
    }
    ledPreviewHold = false;
    unsigned long lookupStart = millis();
    const char* where = nullptr;
    String transitionName;
    if (animValid && animHeldKeyValid && memcmp(animHeldKey, key, 16) == 0 && !(animLazy && animJpegsClobbered)) {
      animStop();
      ledSetMode(LED_OFF);
      ledAtDrawStart = LED_CACHE;
      animIndex = 0;
      animRenderFrame(0);
      showingStartupScreen = false;
      transitionName = drawImageWithTransitionChoice(imageBuffer, DISPLAY_WIDTH, DISPLAY_HEIGHT,
                                                     TRANSITION_DISPLAY_ONLY, /*quick=*/false);
      ledSetMode(LED_DONE);
      notifyDrawn();
      animActive = true;
      animNextAt = millis() + animDelayMs(0);
      animNotifyLoop(true);
      where = "memory";
    } else {
      AnimHeader a;
      size_t body = 0;
      if (animLoadFromSD(key, a, &body)) {
        ledSetMode(LED_OFF);
        ledAtDrawStart = LED_CACHE;
        if (animStartFromPacked(a, body, &transitionName)) {
          memcpy(animHeldKey, key, 16);
          animHeldKeyValid = true;
          where = "SD";
        }
      }
    }
    if (where) {
      Serial.printf("BLE: GIF lookup — shown from %s in %lums\n", where, millis() - lookupStart);
      String msg = "TRANSITION:" + transitionName;
      pMsgChar->setValue(msg.c_str());
      bleNotify(pMsgChar);
      delay(5);
    } else {
      Serial.println("BLE: GIF lookup — not here, the app will send it (saving it when it comes)");
      memcpy(animSaveKey, key, 16);
      animSaveArmedAt = millis();
      animSaveArmed = true;
    }
    uint8_t response = where ? 0x01 : 0x00;
    pCacheChar->setValue(&response, 1);
    bleNotify(pCacheChar);
  }

  // Handle image transfer complete (triggered by lightweight callback)
  // This runs in main task with large stack - safe for SD card/display ops
  // While a frame is arriving nothing is drawn: the old picture stays up, and a transfer cut off by
  // a skip never reaches the screen. The new song appears only here, whole, with a transition.
  if (imageTransferComplete) {
    imageTransferComplete = false;
    const unsigned long tWait = millis() - rxLastDoneAt;  // 1.42 TIMES: last byte -> loop() picks it up
    unsigned long tDecode = 0, tDither = 0;

    Serial.println("Processing image transfer completion...");

    if (completedAnim) {
      // 1.25: a whole GIF. Inflate every frame, draw the first with a transition, then animTick loops it.
      completedAnim = false;
      completedCompressed = false;
      const AnimHeader a = completedAnimHeader;
      const size_t body = completedImageBytes;
      const bool save = completedAnimSave;
      completedAnimSave = false;
      String transitionName;
      const bool ok = animStartFromPacked(a, body, &transitionName);
      pendingTransition = 0xFF;
      completedImageBytes = 0;
      if (!ok) {
        // Not "ERROR: Decompress": that one makes the app send covers raw for the rest of the connection.
        // A JPEG one sends the app back to deflated GIFs for the connection (1.27).
        notifyImageTransferRejected(a.format == IMAGE_FORMAT_DEFLATE ? "ERROR: Animation decompress failed"
                                                                     : "ERROR: Animation JPEG failed");
      } else {
        if (save) {
          memcpy(animHeldKey, completedAnimSaveKey, 16);
          animHeldKeyValid = true;
          animSaveBegin(completedAnimSaveKey, a, body);  // written a chunk at a time after the ACK
        }
        String msg = "TRANSITION:" + transitionName;
        pMsgChar->setValue(msg.c_str());
        bleNotify(pMsgChar);
        delay(5);
        uint8_t success = 0x01;
        pImageChar->setValue(&success, 1);
        bleNotify(pImageChar);
        pMsgChar->setValue("SUCCESS");
        bleNotify(pMsgChar);
      }
    } else {

    bool frameOk = true;
    bool jpegFailed = false;
    if (completedCompressed && completedFormat == IMAGE_FORMAT_JPEG) {
      completedCompressed = false;
      completedFormat = 0;
      unsigned long decodeMs = 0, ditherMs = 0;
      frameOk = decodeJpegFrame(rxPacked, completedImageBytes, (uint8_t*)rxBuffer, &decodeMs, &ditherMs);
      tDecode = decodeMs;
      tDither = ditherMs;
      jpegFailed = !frameOk;
      Serial.printf("BLE: JPEG %u bytes, decode %lums + dither %lums (%s)\n", (unsigned)completedImageBytes,
                    decodeMs, ditherMs, frameOk ? "ok" : "FAILED");
    } else if (completedCompressed) {
      completedCompressed = false;
      completedFormat = 0;
      unsigned long inflateStart = millis();
      size_t outBytes = 0;
      frameOk = inflateFrame(rxPacked, completedImageBytes, (uint8_t*)rxBuffer, &outBytes);
      tDecode = millis() - inflateStart;
      Serial.printf("BLE: Inflated %u -> %u bytes in %lums (%s)\n", (unsigned)completedImageBytes,
                    (unsigned)outBytes, millis() - inflateStart, frameOk ? "ok" : "FAILED");
    }

    if (!frameOk) {
      // Nothing drawn or saved: the old picture stays up and the app resends the frame raw.
      pendingTransition = 0xFF;
      completedImageBytes = 0;
      // A bad JPEG makes the app go back to deflate for the rest of the connection (1.27).
      notifyImageTransferRejected(jpegFailed ? "ERROR: JPEG decode failed" : "ERROR: Decompress failed");
    } else if (pendingTransition == TRANSITION_STORE_ONLY) {
      // Prefetched cover for a song that isn't playing yet: save it from rxBuffer, leave the
      // panel and imageBuffer alone. When that song starts, its cache check is a hit.
      pendingTransition = 0xFF;
      // 1.43: ACK first, then save, so the next cover is already on its way during the ~0.4 s SD write. The next
      // transfer lands in rxBuffer, so the save reads a copy in composeBuffer (scratch for transitions, which
      // only run in loop(), and loop() is busy saving). No compose buffer: save first, as before 1.43.
      const bool ackFirst = composeBuffer != nullptr;
      if (ackFirst) memcpy(composeBuffer, rxBuffer, IMAGE_SIZE);
      uint8_t key[16];
      memcpy(key, (const void*)transferCacheKey, 16);
      unsigned long saveStart = millis();
      if (!ackFirst) saveToCache(key, rxBuffer);
      // ACK on the Image characteristic only. No Message "SUCCESS": that string also confirms a
      // cache-hit render in the app, and a late one could be credited to the next real song.
      uint8_t success = 0x01;
      pImageChar->setValue(&success, 1);
      bleNotify(pImageChar);
      completedImageBytes = 0;
      if (ackFirst) saveToCache(key, composeBuffer);
      Serial.printf("BLE: Prefetch stored (not drawn), save %lums%s\n", millis() - saveStart, ackFirst ? " (after ACK)" : "");
    } else {

    // Do NOT notify the client until display/save finish — otherwise the phone
    // can start the next BLE image while we still mutate imageBuffer (race → half frames / retries).
    // Raw / deflate frames arrive Atkinson-dithered by the phone; JPEG frames (1.27) were dithered
    // just above by tx_dither_atkinson. Either way rxBuffer now holds the final RGB565.

    // The frame is whole: it becomes the picture on the panel (and what saveToCache writes).
    animStop();  // a cover or photo replaces a GIF
    memcpy(imageBuffer, rxBuffer, IMAGE_SIZE);
    showingStartupScreen = false;

    // 1.12: a photo upload is shown but never written to SD.
    const bool displayOnly = (pendingTransition == TRANSITION_DISPLAY_ONLY);
    unsigned long displayStart = millis();
    // New covers pick from every enabled transition, like cache hits (owner's choice 2026-11-22;
    // they used to be limited to QUICK_TRANSITIONS). The app's Transitions page still has a
    // "Quick only" shortcut for anyone who wants new songs fast.
    drawingNewSong = !displayOnly;  // a fresh song cover is a new song; photos keep the usual speed
    uint16_t* withWords = displayOnly ? nullptr : st2ComposeHeld(transferCacheKey);  // 1.37 HOLD words with the cover
    String transitionName = drawImageWithTransitionChoice(withWords ? withWords : imageBuffer, DISPLAY_WIDTH,
                                                          DISPLAY_HEIGHT, pendingTransition, /*quick=*/false);
    drawingNewSong = false;
    if (!displayOnly) {  // 1.36: a song cover (not a photo) may get its title over it
      memcpy(shownSongKey, transferCacheKey, 16);
      shownSongKeyValid = true;
      st2Shown = false;
      if (withWords) st2CommitHeld();
      else st2CoverDrawn = true;
    }
    unsigned long displayTime = millis() - displayStart;
    pendingTransition = 0xFF;  // a later cache hit must not inherit this frame's header byte
    // Green as soon as the cover is on screen, not after the SD save (~0.4 s later).
    ledTakeAlbumColourFromPanel();
    ledSetMode(LED_DONE);
    notifyDrawn();

    // 1.43: the SD save now comes after the ACK (below). Chunks of the next transfer land in rxBuffer, never in
    // imageBuffer, and only loop() changes imageBuffer: while loop() saves, nothing can touch it.
    uint8_t savedKey[16];
    memcpy(savedKey, (const void*)transferCacheKey, 16);

    // 1.12: tell the app which transition just ran (cache hits already do), before the ACK.
    String freshTransitionMsg = "TRANSITION:" + transitionName;
    pMsgChar->setValue(freshTransitionMsg.c_str());
    bleNotify(pMsgChar);
    delay(5);

    {
      // 1.42: every board step of this cover, for the app's Live log (before SUCCESS, so it is logged first).
      // 1.43: no `save`: the save runs after the ACK and holds up nothing the app waits for (serial has it).
      char t[112];
      snprintf(t, sizeof t, "TIMES:new air=%lu,wait=%lu,dec=%lu,dith=%lu,draw=%lu,bytes=%u",
               (unsigned long)rxLastAirMs, tWait, tDecode, tDither, displayTime,
               (unsigned)completedImageBytes);
      pMsgChar->setValue(t);
      bleNotify(pMsgChar);
    }
    Serial.println("Image processing complete!");

    // Client may send the next image only after this point (imageBuffer exclusive use ends here).
    Serial.println("BLE: Signaling SUCCESS (drawn; the SD save follows — chunks go to rxBuffer, safe)");
    uint8_t success = 0x01;
    pImageChar->setValue(&success, 1);
    bleNotify(pImageChar);

    pMsgChar->setValue("SUCCESS");
    bleNotify(pMsgChar);

    completedImageBytes = 0;

    // 1.43: after the ACK. saveToCache updates the LED between its writes, so the green pulse plays as before.
    unsigned long saveStart = millis();
    if (!displayOnly) saveToCache(savedKey);
    Serial.printf("⚡ Processing: %s draw %lums, save %lums (after ACK)\n", transitionName.c_str(), displayTime,
                  millis() - saveStart);
    }  // not store-only
    }  // not an animation
  }

  animTick();
  animSaveStep();

  // The rest of the cache index, one subfolder per pass while nothing is going on (~16 ms each, ~4 s in all
  // for 256), so boot no longer waits for it (2026-12-04, owner: "fix boot scan").
  {
    static bool indexDone = false;
    const bool busy = imageState != WAITING_FOR_SIZE || imageTransferComplete || cacheCheckPending ||
                      animCacheQueryPending || animReplayPending || animActive || animSaving;
    if (!indexDone && !busy && !cacheIndexLoadStep()) {
      indexDone = true;
      Serial.printf("Cache index: %lu covers (subfolders read in %lums of SD time)\n",
                    (unsigned long)cacheEntryCount, cacheIndexLoadMs);
    }
  }

  // The cache's missing subfolders, made while idle (2026-12-04). Making a folder clears a whole cluster on
  // the card: ~540 ms (owner's serial log: every save into a new folder 655-670 ms, into an existing one
  // 120 ms), and that sat in front of each new song's ACK. One mkdir at most every second, only after 3 s
  // with nothing going on; a cache check arriving meanwhile waits at most one mkdir. ~2.5 min once per card.
  {
    static unsigned long lastBusyMs = 0, lastMkdirMs = 0;
    static int nextShard = 0;
    static int madeIdle = 0;
    const bool busy = imageState != WAITING_FOR_SIZE || imageTransferComplete || cacheCheckPending ||
                      animCacheQueryPending || animReplayPending || animActive || animSaving;
    if (busy) {
      lastBusyMs = millis();
    } else if (nextShard < 256 && millis() - lastBusyMs > 3000 && millis() - lastMkdirMs > 1000) {
      lastMkdirMs = millis();
      while (nextShard < 256 && (cacheShardMade[nextShard >> 3] & (1 << (nextShard & 7)))) nextShard++;
      if (nextShard < 256) {
        char path[12];
        snprintf(path, sizeof(path), "/cache/%02X", nextShard);
        const unsigned long t0 = millis();
        SD.mkdir(path);
        cacheShardMade[nextShard >> 3] |= 1 << (nextShard & 7);  // never retried: a save makes it if it failed
        cacheShardLoaded[nextShard >> 3] |= 1 << (nextShard & 7);  // new and empty
        madeIdle++;
        if (madeIdle <= 3 || madeIdle % 32 == 0) {
          Serial.printf("Cache: made subfolder %s while idle (%lums, %d so far)\n", path + 7, millis() - t0, madeIdle);
        }
        nextShard++;
      } else if (madeIdle) {
        Serial.printf("Cache: all 256 subfolders exist (%d made while idle)\n", madeIdle);
      }
    }
  }

  // Handle BLE connection state changes
  static uint32_t disconnectsHandled = 0;
  const uint32_t disconnects = bleDisconnectCount;
  if (!deviceConnected && (oldDeviceConnected || disconnects != disconnectsHandled)) {
    disconnectsHandled = disconnects;
    // Client just disconnected
    linkPhy = 0;
    linkDle = 0;
    linkMtu = 0;
    ledSetMode(LED_OFF);
    resetToWaitingScreen();
    pServer->startAdvertising();  // Restart advertising
    Serial.println("BLE: Restarted advertising after disconnect");
    Serial.println("Display reset to waiting state");
    oldDeviceConnected = deviceConnected;
  }

  // A drop and reconnect while loop() was busy counts as a new connection too (per-connection setup).
  if (deviceConnected && (!oldDeviceConnected || bleDisconnectCount != disconnectsHandled)) {
    disconnectsHandled = bleDisconnectCount;
    // Client just connected
    oldDeviceConnected = deviceConnected;
    ledPreviewHold = false;
    ledSetMode(LED_CONNECTED);  // owner, 2026-12-04: green on connect, both styles (was a consumer rainbow)
    connIntervalFallbackSent = false;

    showingStartupScreen = false;
    // BLE starts before the boot greeting, so the phone can connect and get its cover drawn (cache
    // hit or transfer, both handled earlier in this same loop() pass) before we get here. Drawing the
    // "Play some music" screen then would cover the song, and the app (which got its ACK) would not
    // resend until the next skip. Only show the connected/ready screens when no cover is up.
    if (boardScreen == BOARD_SCREEN_PAIRING) {
      Serial.println("BLE: Connected, waiting for the pairing code");
    } else if (!panelShowsImage) {
      if (boardScreen != BOARD_SCREEN_BOOT) showBootScreen();  // "connecting": the logo, not "searching"
      readyScreenDue = true;
      readyScreenAt = millis() + READY_SCREEN_DELAY_MS;
    } else {
      Serial.println("BLE: Connected with a cover already drawn — keeping it");
    }

    uint16_t mtu = pServer->getPeerMTU(peerConnHandle);
    Serial.printf("BLE: Negotiated MTU = %d bytes\n", mtu);
    linkMtu = mtu;
    publishLink();
    if (mtu < 200) {
      Serial.println("WARNING: Low MTU (" + String(mtu) + "); transfers will be slower.");
    }
    Serial.println("BLE: Client connected, ready for data");
  }

  if (deviceConnected && linkAuthed && millis() - lastHeartbeatMs >= HEARTBEAT_INTERVAL_MS) {
    lastHeartbeatMs = millis();
    pMsgChar->setValue("HB");
    bleNotify(pMsgChar);
  }

  // Small delay to prevent tight loop
  delay(10);
}

// SD Card diagnostic functions
void printCardInfo() {
  Serial.println("========================================");
  Serial.println("SD CARD INFORMATION");
  Serial.println("========================================");

  uint8_t cardType = SD.cardType();
  Serial.print("Card Type: ");
  switch(cardType) {
    case CARD_NONE:
      Serial.println("NONE (No card detected)");
      return;
    case CARD_MMC:
      Serial.println("MMC");
      break;
    case CARD_SD:
      Serial.println("SDSC (Standard Capacity)");
      break;
    case CARD_SDHC:
      Serial.println("SDHC (High Capacity)");
      break;
    default:
      Serial.println("UNKNOWN");
  }

  uint64_t cardSize = SD.cardSize() / (1024 * 1024);
  Serial.printf("Card Size: %llu MB\n", cardSize);

  uint64_t totalBytes = SD.totalBytes() / (1024 * 1024);
  Serial.printf("Total Space: %llu MB\n", totalBytes);

  uint64_t usedBytes = SD.usedBytes() / (1024 * 1024);
  Serial.printf("Used Space: %llu MB\n", usedBytes);

  uint64_t freeBytes = (SD.totalBytes() - SD.usedBytes()) / (1024 * 1024);
  Serial.printf("Free Space: %llu MB\n\n", freeBytes);
}

void testFileOperations() {
  Serial.println("========================================");
  Serial.println("FILE OPERATIONS TEST");
  Serial.println("========================================");

  // Test 1: Create directory
  Serial.println("1. Creating /test directory...");
  if (SD.mkdir("/test")) {
    Serial.println("   ✓ Directory created\n");
  } else {
    if (SD.exists("/test")) {
      Serial.println("   ✓ Directory already exists\n");
    } else {
      Serial.println("   ✗ FAILED to create directory\n");
      return;
    }
  }

  // Test 2: Write file
  Serial.println("2. Writing test file...");
  File file = SD.open("/test/hello.txt", FILE_WRITE);
  if (file) {
    file.println("Hello from ESP32-S3!");
    file.println("SD card is working!");
    file.close();
    Serial.println("   ✓ File written\n");
  } else {
    Serial.println("   ✗ FAILED to open file for writing\n");
    return;
  }

  // Test 3: Read file
  Serial.println("3. Reading test file...");
  file = SD.open("/test/hello.txt", FILE_READ);
  if (file) {
    Serial.println("   File contents:");
    while (file.available()) {
      Serial.write(file.read());
    }
    file.close();
    Serial.println("   ✓ File read successfully\n");
  } else {
    Serial.println("   ✗ FAILED to open file for reading\n");
    return;
  }

  Serial.println("========================================");
  Serial.println("FILE OPERATIONS: ALL TESTS PASSED!");
  Serial.println("========================================\n");
}

void showTroubleshooting() {
  Serial.println("========================================");
  Serial.println("TROUBLESHOOTING");
  Serial.println("========================================");
  Serial.println("SD card initialization failed!");
  Serial.println("\nPossible issues:");
  Serial.println("1. No SD card inserted");
  Serial.println("2. Card not formatted as FAT32");
  Serial.println("3. Card >32GB (needs special formatting)");
  Serial.println("4. Fake/damaged SD card");
  Serial.println("5. Poor contact in SD card slot");
  Serial.println("6. Incompatible SD card type");
  Serial.println("\nRecommendations:");
  Serial.println("- Try a different SD card");
  Serial.println("- Use 2-32GB card");
  Serial.println("- Format as FAT32");
  Serial.println("- Check card is fully inserted");
  Serial.println("- Try cleaning card contacts");
  Serial.println("========================================\n");
}
