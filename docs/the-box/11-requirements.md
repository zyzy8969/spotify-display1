# the box — Market Requirements Document

*This document is confidential and subject to change. For internal use only. No external
commitments can be made based on this document since it is in early planning stages.
Content and timing are very likely to change.*

**Company:** Independent (no company yet)  ·  **Feature / Product:** the box
**Author:** zyan  ·  **Contact:** —  ·  **Date created:** 2026-11-26  ·  **Date last updated:** 2026-11-26

## Overview of Target Release
Goal: **the box V2**, first proven through PCB v1 and pre-orders ([14](14-release-plan.md)): a keychain
a stranger can reserve, then set up alone and wear. (Revised 2026-11-26: was a 25-unit devkit batch.) Market forces: friend testers would buy "if it were a real product"; $25 badge pins show the
form sells; Spotify's 2025/2026 developer rules decide who can connect. Other artifacts: [00](00-gap-analysis.md)–[10](10-roadmap.md).
Driven by **content** (ships when exit criteria in [14](14-release-plan.md) are met), not a date.

> Inherited caveat ([01](01-market-problems.md)): evidence counts are tiny (builder + informal friends +
> public listings/policies). Priorities rank hypotheses, not validated demand.

Impact scale: 5 = minimum purchase criteria · 4 = potentials lose time/money · 3 = hard to reach a primary
goal · 2 = difficulty with a non-primary goal · 1 = not in target segment.

## Requirements

### GROUP #1 — A stranger can set it up (Group Order 1)
Without these, nobody outside the builder's room can use it.

**Requirement #1 — Can't get started without the builder**
Maya (or Jordan's gift recipient) has a new keychain and no way to pair it and connect her music without
someone who knows the code, once per owner, on the first day.
**Priority:** 2 (inputs) × 5 (impact) = **10**

**Requirement #2 — Locked out by Spotify's developer limits**
Maya has a Spotify account but the app's shared access allows only 5 users and needs Premium, every time a
6th buyer signs in.
**Priority:** 1 × 5 = **5**

**Requirement #3 — Can't install the app**
Maya has an iPhone and cannot install an unsigned, sideloaded app, once per owner.
**Priority:** 1 × 5 = **5**

### GROUP #2 — It shows my music by itself (Group Order 2)
**Requirement #4 — My music is invisible**
Maya has no way to show what she is listening to when she's out, with every song (dozens of times a day).
**Priority:** 3 × 3 = **9**

**Requirement #5 — Not on Spotify**
Maya listens on Apple Music and the keychain can't follow it, every time she plays music.
**Priority:** 1 × 4 = **4**

**Requirement #6 — The picture lags the song**
Maya skips a track and the old cover stays up for seconds, several times per listening session.
**Priority:** 1 × 2 = **2**

### GROUP #3 — Worth wearing (Group Order 3)
**Requirement #7 — Looks like a toy**
Maya won't hang a thick, low-res screen on her bag, at the moment of purchase and every day after.
**Priority:** 2 × 3 = **6**

**Requirement #8 — Another thing to charge**
Maya finds the keychain dead by the afternoon, on heavy-use days.
**Priority:** 1 × 3 = **3**

**Requirement #9 — Sometimes I want my own picture**
Maya wants a photo or GIF instead of a cover when she isn't listening, a few times a week.
**Priority:** 1 × 2 = **2**

### GROUP #4 — Social (Group Order 4)
**Requirement #10 — Who around me shares my taste?**
Maya has no way to find out whether someone nearby with a box of their own likes the same music, whenever she
meets another owner. Planned as keychain-to-keychain matching of cached songs (TODO_SWIFT #18, Bluetooth
or ESP-NOW, no extra hardware; optional NFC tap-to-pair). Only useful once many people own one.
**Priority:** 1 × 2 = **2**

## Persona Details
See [05-personas.md](05-personas.md): Maya (user, often self-buyer), Jordan (gift buyer).

## Requirements Summary
| Name | Market Evidence | Impact | Priority (Evidence × Impact) | Group Name | Group Order |
| :--- | ---: | ---: | ---: | :--- | ---: |
| #1 Can't get started without the builder | 2 | 5 | 10 | Stranger can set it up | 1 |
| #2 Locked out by Spotify limits | 1 | 5 | 5 | Stranger can set it up | 1 |
| #3 Can't install the app | 1 | 5 | 5 | Stranger can set it up | 1 |
| #4 My music is invisible | 3 | 3 | 9 | Shows my music by itself | 2 |
| #5 Not on Spotify | 1 | 4 | 4 | Shows my music by itself | 2 |
| #6 Picture lags the song | 1 | 2 | 2 | Shows my music by itself | 2 |
| #7 Looks like a toy | 2 | 3 | 6 | Worth wearing | 3 |
| #8 Another thing to charge | 1 | 3 | 3 | Worth wearing | 3 |
| #9 Own picture sometimes | 1 | 2 | 2 | Worth wearing | 3 |
| #10 Peer-to-peer taste match | 1 | 2 | 2 | Social | 4 |

## Approvals
| Name | Title | Date | Signature |
| :--- | :--- | :--- | :--- |
| zyan | Product Manager / Developer / Everything | | |

## Change Tracking
| Version | Date | Changes | Reason |
| :--- | :--- | :--- | :--- |
| 1.0 | 2026-11-26 | Initial draft | Product Manager Copilot run |
