# Distinctive Competencies — Flexchain

**Company:** Independent (no company yet)  ·  **Feature / Product:** Flexchain
**Author:** zyan  ·  **Date created:** 2026-11-26  ·  **Version:** 1.0

Brainstorm attributes where Flexchain delivers value, then test each:
*valued? · materially different? · provable?*

> Inherited caveat ([01](01-market-problems.md)): "Valued" is unproven for every row; it rests on the
> builder's own use and informal friend feedback.

| Attribute | Valued? | Different? | Proof |
| :--- | :---: | :---: | :--- |
| **Follows your music automatically** — the cover changes when the song changes, app in the background | Y? | **Y** | Working today (1 Hz poll, BLE state restoration). Badge pins and photo keychains need manual uploads. |
| **Changes feel instant** — on-device cache of every cover, next 5 queued covers prefetched, DEFLATE transfer | Y? | **Y** | Firmware telemetry `CACHE_HIT_MS`, StatsView transfer log; cached covers draw without a transfer. |
| **Never shows a half picture; animated transitions** — 107 transitions, app mirrors the board exactly (shared C++ core) | Y? | **Y** | Built and running; webcam-verified drawing. No competitor listing mentions transitions. |
| **Premium screen in a small square** — 2.0" 460x460 AMOLED, ~42 mm case, aluminium tier | Y? | Y | **Not provable yet**: schematic rev 0.1, no board built. |
| Photos and GIFs (GIPHY or your own video) | Y | N | Table stakes: $25 badge pins show photos/video/GIF. |
| Whole stack built by one person (firmware, app, PCB, case) | N (buyers don't buy this) | Y | Repo history. Valuable for speed and cost, not a selling point. |
| Low price | Y | N | Not true: prototype parts cost more than a badge pin's retail price. |
| Spotify integration | Y | Y | **At risk**: Spotify dev-mode limit of 5 users per Client ID (see [README](README.md)). |
| Peer-to-peer "music similarity score" | ? | Y | Planned only (TODO_SWIFT #18). |

## Articulate your Distinctive Competencies
Attributes that are valued (assumed) **and** different **and** provable:

1. **Distinctive Competency:** Flexchain keeps itself current — it shows what you are playing without you touching the app.
2. **Distinctive Competency:** Cover changes land fast and whole, because every cover is cached on the keychain and upcoming ones are sent ahead.
3. **Distinctive Competency:** Every change is a crafted moment — animated transitions, mirrored live in the app.

(4, once the V2 board exists: a sharp AMOLED screen in a thin square that looks like a product, not a toy.)

## How these map to market problems
| Distinctive Competency | Market problem it lets us win | Evidence |
| :-- | :-- | :-- |
| Keeps itself current | "Badge screens make me upload by hand; I won't keep it fresh." | Product works; demand unproven |
| Fast, whole changes | "It should feel alive, not snap or tear." | Telemetry; demand unproven |
| Crafted transitions | "Cheap keychain screens look like toys." | Built; demand unproven |
