# Product Canvas / Business Case — the box music keychain

**Company:** Independent (no company yet)  ·  **Feature / Product:** the box
**Author:** zyan  ·  **Date created:** 2026-11-26  ·  **Version:** 1.0
**Recommendation:** **GO WITH CONDITIONS** — build PCB v1 as the demo (owner's plan, 2026-11-26), test demand with refundable V2 reservations, and order V2 production only when the reservation, music-access and unit-cost conditions below are met.

## 1. Value Proposition
- **Market opportunity (problem):** "I can't show what I'm listening to in real life; screen gadgets go stale and look like toys." Evidence: n = 1 + informal friends ([01](01-market-problems.md)). **Unvalidated.**
- **Buyer persona:** Maya (self-purchase) and Jordan (gift)  •  **User persona:** Maya ([05](05-personas.md))
- **Positioning statement:** For music lovers who wear their taste, the box ends the hidden-in-your-phone problem by showing every album cover on your keychain, automatically.
- **Strategic alignment:** Win Potentials × Improve Existing / Invest in New Tech / Offer New Products ([07](07-strategy-matrix.md)).

## 2. Value Creation
| Dimension | Assessment |
| :--- | :--- |
| Distinctive competencies leveraged | Keeps itself current; fast whole changes via cache + prefetch; crafted transitions ([03](03-distinctive-competencies.md)) |
| Competitive landscape | $24-26 badge pins (manual, cheap); $6-12 photo keychains; DIY displays; do nothing. Fight on music + freshness, not price ([04](04-competitive-landscape.md)) |
| Impact to buyers/users | Self-expression, gift value. Downsides: setup of music access, Premium requirement, charging |
| Investment level | Solo builder; devkit edition reuses everything; V2 needs PCBA, certification, case tooling, Apple Developer Program |

## 3. Value Capture

### Unit cost estimate (per keychain)
Known prices are from hardware/pcb/README.md (single-unit / small-quantity, 2026-11-25). Everything marked ~ is an **assumption** to replace with real quotes.

| Line | Maker edition (devkit) | V2 prototype tier | V2 product tier |
| :--- | ---: | ---: | ---: |
| Screen | in board | $20.80 (OSPTEK AMOLED demo-kit price) | $20.80 |
| Board / module | ~$18 (Waveshare devkit) | ~$7 (WROOM-2-N32R16V) | ~$7 |
| Storage | ~$4 (microSD) | ~$8 (512 MB SD NAND) | ~$39 (2 GB SD NAND, LCSC listing) |
| Power (charger, buck-boost, gauge) + misc parts | in board | ~$6 | ~$6 |
| Battery | ~$3 | ~$3 (500 mAh) | ~$3 |
| PCB + turnkey assembly | — | ~$20 | ~$20 |
| Case | ~$3 (printed) | ~$3 (printed) | ~$20 (aluminium + magnets) |
| Packaging, keyring | ~$3 | ~$3 | ~$5 |
| **Unit cost** | **~$31** | **~$71** | **~$121** |

Per-sale costs on top: payment fees ~3% + $0.30, shipping ~$5-8 [ASSUMPTION]. Fixed costs: Apple Developer
Program $99/yr; radio/EMC compliance for V2 (pre-certified module helps; budget TBD) [ASSUMPTION].

**Price targets (owner, 2026-11-28):** 1.63" model about **$50-60**; 2.0" model **$100 max**. Selling direct
online, keep the all-in unit cost near a third to two-fifths of price: ~$18-24 (1.63") and ~$35-40 (2.0").
The 1.63" board (`hardware/pcb/concepts/`) has no costed BOM yet; fill it in when a concept is chosen.
Neither the 1.63" nor the 2.0" model reaches its target with the 2 GB SD NAND (~$39-46 on its own).

**Read-out (2026-11-26):** at the $30-60 target, only the maker edition can make money. V2 product tier costs about
double the $60 target and more than the $100 ceiling. The two biggest levers are **storage** (2 GB SD NAND
~$39) and the **screen** ($20.80 at single-unit price); get volume quotes before deciding V2 pricing.

- **Market size:** [ASSUMPTION] Spotify's paid users are counted in the hundreds of millions, and the
  Premium requirement limits the box to them. The real limit early on is reach, not market size: count
  waitlist sign-ups instead of estimating TAM.
- **Revenue model (scenario, not forecast):**

| Period | Units | Unit Price | Revenue | Unit cost | Gross contribution |
| :--- | ---: | ---: | ---: | ---: | ---: |
| PCB v1 demo run (2027) | 3-5 boards, not sold | — | $0 | prototype-tier parts; manufacturing charges possibly 50% off via PCBWay Future Innovators Program (components, shipping, taxes not covered) | cost only |
| V2 reservations (2027) | 50 deposits | $10 refundable | $500 held, not earned | — | — |
| (Alternative not chosen) devkit batch | 25 | $49 | $1,225 | $31 | ~$240 after fees (~$1.77) & shipping (~$6.50) per unit |
| Y2 (2028), V2 prototype tier | 300 | $89 | $26,700 | $71 | ~$2,560 after fees & shipping |
| Y2 alt, V2 product tier | 300 | $99 | $29,700 | $121 | **negative** |

- **Cost model:** Estimation model (solo, unpaid founder time not costed).
- **Projected profit / contribution:** small positive for maker edition and V2 prototype tier; negative for V2 product tier at today's part prices.
- **Distribution strategy:** direct online (own page / Etsy / Tindie-style maker marketplace) + short-video awareness; app via TestFlight first, App Store later.
- **Success metrics:** Value — units sold, gross margin per unit · Quality — return rate, "drawn correctly" rate · Progress — weeks to ship batch · Satisfaction — % of buyers who finish setup alone, would-recommend.

## 4. Buy, Build or Partner
1. Leverages distinctive competencies? **Firmware + app: yes → Build.**
2. PCB assembly and case: not a competency → can we make it at low cost? No (no factory) → have time? Yes → skills available internally? **No → Partner** (PCBWay turnkey, already chosen; a CNC shop for aluminium).
3. Music data: can't build → **Partner** (Spotify / Apple; terms decide what's allowed).

## 5. Risk & assumptions
- **Spotify access** — dev mode: Premium + 5 users per Client ID (from 9 Mar 2026); extended access only for organizations with a launched service and (reported) ~250k MAU. *Breaks the model if* buyers can't or won't create their own Client ID, or if Spotify's Developer Terms forbid this hardware use. → check terms; build Apple Music path.
- **"Spotify" in the name or marketing** — trademark; product is now named the box (formerly Flexchain), keep it that way.
- **Unit cost** — prices above are single-unit; volume could be much lower *or* MOQ-bound (e.g. WROOM-1-N16R16VA MOQ 3,250).
- **App distribution** — strangers can't use the unsigned sideloaded IPA; needs paid Apple account.
- > TODO: PCBWay quote at 10/100/500; real courier rates; certification quote; friend-tester count.

## 6. Recommendation
**GO WITH CONDITIONS.** Owner's plan (2026-11-26): build PCB v1 (funded partly by the PCBWay Future
Innovators Program), advertise it to friends and school, on TikTok / Instagram and an own website, then
take V2 pre-orders. Apple Developer account after the first PCB. Owner is 18+ and can hold the accounts.
Order V2 production only when: (1) ≥ 50 refundable reservations, ≥ 30 of them from strangers; (2) a
music-access path that works for every buyer is confirmed and stated on the page; (3) a real PCBWay quote
puts V2 unit cost ≤ 60% of the price reservers accept; (4) sponsored PCB v1 boards are kept as demo units
(the student program excludes commercial production and resale).

Funding note: the student program discounts approved manufacturing charges only. The most expensive V2
parts (AMOLED ~$20.80, 2 GB SD NAND ~$39) are components, so the discount does not cover them.
