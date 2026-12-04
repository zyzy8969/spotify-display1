# Competitive Landscape — wearable / carry-on screens for music and photos

**Company:** Independent (no company yet)  ·  **Feature / Product:** the box
**Author:** zyan  ·  **Date created:** 2026-11-26  ·  **Version:** 1.0
**The comparison universe:** Bluetooth badge display pins · LCD photo keychains · Divoom pixel-art gadgets ·
DIY "now playing" displays · static Spotify-code keychains · doing nothing (phone lock screen, Spotify share to stories)

| Competitor / Alternative | Strengths | Weaknesses | Our winning strategy (fight or run) |
| :-- | :-- | :-- | :-- |
| **Bluetooth badge display pins** (Walmart third-party, ~$24-26: 1.8" IPS touch, app, photo/video/GIF) | Cheap; on sale now; video and GIF | Manual uploads; generic white-label apps; no music link | **Fight on music + freshness**: "it changes with your song". **Run on price**: don't try to be $25. |
| **LCD photo keychains** (Coby, Nextar etc., ~$6-12 used/new) | Very cheap; simple | Old low-res LCD; manual; looks dated | Run: not the same buyer. |
| **Divoom** (Pixoo backpacks $140-200 at retail/sale; pixel-art ecosystem) | Brand, community, app ecosystem | Pixel art, bulky, not a keychain | Run head-on; borrow the idea of a community/gallery later. |
| **DIY Spotify displays** (SparkFun LED matrix, Pimoroni Presto, Raspberry Pi frames, Product Hunt CoverArtDisplay) | Free/cheap for makers; prove the desire exists | Desk-bound; needs building | Not competitors for non-makers; use as proof of demand and as a community to reach. |
| **Static Spotify-code keychains** (acrylic, Etsy-style) [ASSUMPTION: price ~$10-20, not checked] | Cheap gift; one song forever | Static | Fight in gifting: "a song-code keychain that is always the current song". |
| **Do nothing** (lock screen, Spotify share to Instagram stories) | Free; already there | Not physical; not always-on | The real competitor. Win only if it looks good enough to wear. |

## Where we win
Automatic, music-linked, good-looking: no listed product combines a screen that updates with your music
and a keychain form. Distinctive competencies 1–3 ([03](03-distinctive-competencies.md)).

## Where we should not fight
- **Price** against $25 badge pins (they have scale and white-label supply).
- **Spotify branding**: we cannot use "Spotify" in the product name or imply partnership.
- **Android** for now (iOS-only app).

## Evidence
Prices from public listings (Walmart, eBay, divoom.com), not purchases. No win/loss data
([02](02-win-loss-findings.md)). Sources:
[Walmart badge pin](https://www.walmart.com/ip/13231761833) ·
[Coby DP-151](https://www.ebay.com/p/20006446592) ·
[Divoom sale](https://divoom.com/collections/divoom-sale) ·
[SparkFun album art display](https://sparkfun.com/news/2859) ·
[Pimoroni Presto Spotify](https://forums.pimoroni.com/t/presto-spotify-now-playing-and-control/27325) ·
[CoverArtDisplay on Product Hunt](https://www.producthunt.com/products/spotify-coverartdisplay)

---

# Solution Matrix — music/photo carry-on displays

Axes: X = Impact to Customer (Low→High), Y = Depth of Investment (Low→High).

| | Low Impact | High Impact |
| :-- | :-- | :-- |
| **High Investment** | "Why?" — Divoom backpack-size pixel screens (for a keychain buyer) | **Strategic Vision** — the box V2 (AMOLED, custom PCB, aluminium) |
| **Low Investment** | Utilities — LCD photo keychains, static song-code keychains | **No Brainer** — the box on today's devkit + 3D-printed case; badge pins |

**Our products:** devkit version of the box (No Brainer: today's demo), PCB v1 / the box V2 (Strategic Vision).
**Competitors' products:** badge pins (No Brainer, cheap), photo keychains (Utilities), Divoom (Why? for this buyer).
**Read-out:** owner's choice (2026-11-26): build PCB v1 as the demo, prove demand with V2 pre-orders, and
spend on V2 production only once reservations come in. Keep PCB v1 spending small (student program discount).
