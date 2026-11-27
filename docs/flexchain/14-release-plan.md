# Release Charter — Flexchain PCB v1 demo + V2 pre-orders

**Company:** Independent (no company yet)  ·  **Feature / Product:** Flexchain
**Author:** zyan  ·  **Date created:** 2026-11-26  ·  **Version:** 1.1
**Project Name:** PCB v1 + pre-orders   **Release Theme:** "Show it's real, then ask people to reserve one"
**Schedule:** content-driven — the pre-order page opens when the exit criteria below are met (no date; school comes first)

**Naming used in this dossier:** **PCB v1** = the first custom board (AMOLED, prototype tier: printed case,
512 MB storage). hardware/pcb/README.md calls this the "V2 board" because it replaces the devkit.
**Flexchain V2** = the product people pre-order (the board after what PCB v1 teaches).

## Plan (owner's decision, 2026-11-26)
Build PCB v1 → advertise it (friends and school, TikTok / Instagram, own website) → see if there's a
market → take pre-orders for V2. The Apple Developer account comes after the first PCB.
Funding: apply to the **PCBWay Future Innovators Program** for the first PCB run.

> **Check before applying:** the program covers education and non-commercial student projects, and
> generally excludes commercial production and resale. It discounts approved manufacturing charges, not
> components, shipping or taxes. So sponsored PCB v1 boards should be demo and learning units, never
> sold. Pay for V2 production normally. Confirm the terms with PCBWay.
> ([program page](https://www.pcbway.com/project/sponsor/future-innovators-program.html),
> [All3DP summary](https://all3dp.com/4/pcbways-new-student-program-takes-50-off-3d-printing-cnc-and-pcbs/))

## Themes
- **PCB v1 works on the desk** — the AMOLED board draws covers from the app, end to end.
- **Something to show** — a short video and a page that make strangers want one.
- **Honest pre-orders** — reservations with a clear refund rule, a clear "what you need" (iPhone,
  music app, Spotify Premium for now) and no promised ship date.

## Deliverables (what we have agreed to deliver)
Based on **[13-prd.md](13-prd.md) v1.1**.
### PCB v1 works on the desk
Current hardware status (owner, 2026-11-26): 2 broken screens; a case that holds everything but needs
work; a side button ordered and not yet attached; a new screen on the way; the 2.0" AMOLED still to order and test.
- Order and test the 2.0" AMOLED (demo kit) with the ESP32-S3 — size: M, confidence: med
- Finish schematic review and PCB layout; PCBWay quote and program application — size: L, confidence: low
- Firmware for the new screen (460x460, QSPI) — needs BLE protocol and pin changes (ask first, per CLAUDE.md) — size: L, confidence: med
- Attach and wire the side button on the current build — size: S, confidence: high
### Something to show
- 30-second video: a song skip → cover transition, on a bag or keys — size: S, confidence: high
- One-page site: what it does, what you need, reserve button — size: S, confidence: high
### Honest pre-orders
- Decide the music-access plan before taking money (own Spotify developer app per buyer / Apple Music later) — size: M, confidence: low
- Reservation: refundable deposit (suggested $5-10) instead of full price until the V2 unit cost is known — size: S, confidence: high

### Exit criteria (pre-order page opens when all are true)
1. PCB v1 (or the AMOLED demo kit on the current board) shows covers on video, filmed live.
2. Music-access plan written down and stated on the page.
3. Refund rule and "no fixed ship date" stated on the page.
4. A V2 price range chosen from a real PCBWay quote (not the single-unit estimates in [09](09-product-canvas.md)).

### Major milestones
| Milestone | Target date |
| :--- | :--- |
| AMOLED demo kit ordered and drawing a cover | when parts arrive |
| PCB v1 layout done, quote + program application sent | not dated (school first) |
| PCB v1 boards assembled and working | not dated |
| Video + page live (waitlist only) | can start before PCB v1 |
| Pre-orders open | when exit criteria are met |

## Change plan
| Driver | What will drive the plan? | How will you deal with change? |
| :--- | :--- | :--- |
| Scope | **Drives** — PCB v1 must work before pre-orders | Open a free waitlist first if PCB v1 slips |
| Schedule | Flexes around school | Re-forecast once a month |
| Resources | Fixed: one person, free time, program discount | Keep the board identical for v1 and V2 where possible |

## Signatures
*This document lists what we have agreed to deliver. By signing below, I acknowledge
that this is the current plan and that I will inform product management and project
management if the plan changes.*

| Name | Title | Date | Signature |
| :--- | :--- | :--- | :--- |
| zyan | Product Manager / Developer / QA | | |
