# Problem-Oriented Capabilities — Flexchain / Maya

**Company:** Independent (no company yet)  ·  **Feature / Product:** Flexchain
**Author:** zyan  ·  **Date created:** 2026-11-26

| Market Problems (persona's first person) | Problem-Oriented Capability | Product Features |
| :--- | :--- | :--- |
| "I can't show what I'm listening to in real life." | Always the current song | ~1 Hz now-playing poll, background BLE (state restoration), cover → RGB565 → keychain |
| "Screen gadgets make me upload by hand; they go stale." | Always the current song | Automatic send on track change; queue prefetch of next 5 covers |
| "Waiting for the picture kills the moment." | Instant favourites | SD cache with in-memory index (up to 1024+), cache-key probe, DEFLATE transfer |
| "Keychain screens look like toys." | Made to be seen | 107 animated transitions; V2: 460x460 AMOLED, aluminium tier, Atkinson dithering |
| "It should never glitch or show half a picture." | Made to be seen | Whole-frame-then-show (rxBuffer), ACK after draw + save, panel window resync |
| "Sometimes I want my own picture, not a cover." | Your pictures too | Photo upload + cache, GIFs from GIPHY or 4 s of video, start-up picture |
| "I don't know if it's working without fiddling." | Glance-and-go app | Now Playing status, live strip, confirmed-drawn state (`DRAWN`, `CACHE_RENDERED`), status LED |
| "Another gadget to charge every night." | (gap) | V2: 400-500 mAh cell, fuel gauge — battery life not yet measured |
