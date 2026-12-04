# Product Requirements Document — the box V2 (via PCB v1 + pre-orders)

*Confidential and subject to change. For internal use only. No external commitments
can be made based on this document since it is in early planning stages. Content and
timing are very likely to change.*

**Company:** Independent (no company yet)  ·  **Feature / Product:** the box
**Author:** zyan  ·  **Contact:** —  ·  **Date created:** 2026-11-26  ·  **Version:** 1.0

## 1. Overview of the target release
Goal of this release (revised 2026-11-26, owner's plan): build PCB v1 (AMOLED custom board) as a working
demo, advertise it (friends and school, TikTok / Instagram, own website), and take V2 pre-orders to learn
whether strangers will reserve one and at what price. When V2 ships, buyers must be able to set it up alone.
Market forces driving it: friend testers' conditional "would buy"; $24-26 badge display pins prove the
form sells; Spotify's developer access limits (5 users per Client ID, Premium required) force a per-buyer
setup path now.
Driven primarily by: **content**. Target window: Q2 2027 (estimate, not a commitment).
Related artifacts: [positioning](06-positioning.md), [roadmap](10-roadmap.md), [canvas](09-product-canvas.md), [MRD](11-requirements.md), [scenarios](12-use-scenarios.md), [functional requirements](17-functional-requirements.md).

## 2. Personas
### Buyer persona — Jordan (gift) / Maya (self)
Wants a personal, noticeable gift under ~$60 that works with the recipient's phone and music app. Objections: setup, Android/Apple Music, Premium.
### User persona — Maya, 19
iPhone, music every day, decorates bag and keys; wants to show her taste with zero effort; won't wear something that looks cheap. ([05](05-personas.md))

## 3. Market problems (persona's first person, with evidence)
- "I can't get it working without the person who made it." — evidence: 2 (onboarding open decision; friends)
- "I can't show what I'm listening to in real life." — evidence: 3 (builder, friends, DIY-display community)
- "Most keychain screens look like toys." — evidence: 2 (friends, competitor listings)
- "Another gadget to charge." — evidence: 1

## 4. Requirements (grouped, prioritized)
### GROUP 1 — A stranger can set it up
1. **First-run setup** — Maya has a new keychain and no way to pair it and connect her music without help, once per owner. Priority: 2 × 5 = **10**.
2. **Music access per buyer** — Maya is blocked by the shared app's 5-user / Premium limit when she signs in. Priority: 1 × 5 = **5**.
3. **Installable app** — Maya can't install an unsigned sideloaded app. Priority: 1 × 5 = **5**.
### GROUP 2 — It shows my music by itself
4. **Automatic cover** — Maya can't show her music when out, every song. Priority: 3 × 3 = **9** (largely built).
5. **Apple Music** — Priority: 1 × 4 = **4** (research in this release; build later).
6. **Cover keeps up with skips** — Priority: 1 × 2 = **2**.
### GROUP 3 — Worth wearing
7. **Looks like a product** — Priority: 2 × 3 = **6**.
8. **Lasts a day** — Priority: 1 × 3 = **3**.
9. **Own photo/GIF** — Priority: 1 × 2 = **2** (built).

## 5. Use scenarios (day-in-the-life)
**Birthday unboxing** — Maya opens the box she was given. Today she would be stuck at the Bluetooth screen and a Spotify "not allowed" error, and would put it back in the box. Once per owner. It decides whether the product is used at all.
**Between classes** — Maya wants a friend to see the album she's had on repeat. Today she has to unlock her phone and turn it around. Dozens of times a day.
More in [12-use-scenarios.md](12-use-scenarios.md).

## 6. Requirements summary
| Requirement | Persona | Market Evidence | Impact | Priority | Group | Group Order |
| :--- | :--- | ---: | ---: | ---: | :--- | ---: |
| First-run setup | Maya | 2 | 5 | 10 | Stranger can set it up | 1 |
| Music access per buyer | Maya | 1 | 5 | 5 | Stranger can set it up | 1 |
| Installable app | Maya | 1 | 5 | 5 | Stranger can set it up | 1 |
| Automatic cover | Maya | 3 | 3 | 9 | Shows my music | 2 |
| Apple Music | Maya | 1 | 4 | 4 | Shows my music | 2 |
| Cover keeps up with skips | Maya | 1 | 2 | 2 | Shows my music | 2 |
| Looks like a product | Maya/Jordan | 2 | 3 | 6 | Worth wearing | 3 |
| Lasts a day | Maya | 1 | 3 | 3 | Worth wearing | 3 |
| Own photo/GIF | Maya | 1 | 2 | 2 | Worth wearing | 3 |

## 7. Out of scope / non-goals
- Shipping V2 units (this release ends at reservations).
- Selling PCB v1 boards (student-program sponsored boards are demo units only).
- Android app. Peer-to-peer similarity. Aluminium case. Using "Spotify" in the product name.
- Apple Music *build* (research only).

## 8. Success metrics
| Metric category | Metric | Current | Goal |
| :--- | :--- | :--- | :--- |
| Value | Paid reservations (refundable deposit) | 0 | ≥ 50, ≥ 30 from strangers |
| Value | V2 unit cost as % of price (real quote) | ~121% of $100 (estimate) | ≤ 60% |
| Quality | PCB v1 draws covers correctly on video | not built | yes |
| Progress | Waitlist sign-ups | 0 | 200 |
| Satisfaction | Reservers who'd still buy at the final price | — | ≥ 70% |
| Satisfaction (at V2 ship) | Buyers who finish setup alone | — | ≥ 80% |

## 9. Dependencies & risks
- **Spotify Developer Terms** — may not permit this use even with per-buyer Client IDs. → read the terms before selling; fall back to photo/GIF + Apple Music.
- **Apple Developer Program ($99/yr)** for TestFlight — owner plans to join after the first PCB; zyan is 18+, so can hold it.
- **PCBWay Future Innovators Program** — covers non-commercial student projects; resale generally excluded; components, shipping, taxes not covered. → PCB v1 boards stay demo units.
- **Current build:** 2 broken screens, button not attached, AMOLED not yet ordered.
- **Battery runtime unknown** → measure before promising "lasts a day".

## 10. Approvals
| Name | Title | Date | Signature |
| :--- | :--- | :--- | :--- |
| zyan | Product Manager / Developer | | |

## 11. Change tracking
| Version | Date | Changes | Reason |
| :--- | :--- | :--- | :--- |
| 1.0 | 2026-11-26 | Initial draft | Product Manager Copilot run |

## Open questions / evidence to gather
- > TODO: what the 4-10 friend testers said ([01](01-market-discovery-friend-testers.md)).
- > TODO: Spotify vs Apple Music split among buyers (owner not sure).
- > TODO: confirm Spotify terms allow a per-buyer Client ID setup for a sold device.
- > TODO: measured battery life on the devkit.
- [ASSUMPTION: buyers are iPhone users aged 15-30.]
