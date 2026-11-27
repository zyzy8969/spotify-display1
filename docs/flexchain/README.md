# Flexchain — product dossier

**Company:** Independent (no company yet)  ·  **Feature / Product:** Flexchain
**Author:** zyan  ·  **Date created:** 2026-11-26

Market-driven product dossier for **Flexchain**, the music keychain built in this repo (today's working
name in code: "Spotify Display"). Written with the Product Manager Copilot skills
(Pragmatic Framework: Foundations → Focus → Build → Go-to-market).

**Read this first:** almost every market claim here is an **assumption** until it is checked with people
who are not the builder. Evidence on hand (2026-11-26): the owner's daily use, informal friend testing
("good feedback, would buy if it were a real product", count not recorded), and public listings of
competing keychain/badge displays. No buyers, pre-orders, surveys or prices paid yet.

**Start here: [NEXT_STEPS.md](NEXT_STEPS.md)** — the step-by-step list to follow, phase by phase.
The live, updatable version (statuses, notes, add tasks) is the **Flexchain Roadmap** artifact:
https://claude.ai/artifact/8TzuJxK3hgfJHRhvZU1sGF — keep that one current.

## Dossier

| # | Stage | File |
|---|---|---|
| 00 | Where do we stand? | [00-gap-analysis.md](00-gap-analysis.md) + [action plan](00-gap-analysis-action-plan.md) |
| 01 | Market problems | [01-market-problems.md](01-market-problems.md) + [discovery: friend testers](01-market-discovery-friend-testers.md) |
| 02 | Win/loss | [02-win-loss-interview-guide.md](02-win-loss-interview-guide.md) + [findings](02-win-loss-findings.md) |
| 03 | Distinctive competencies | [03-distinctive-competencies.md](03-distinctive-competencies.md) |
| 04 | Competitive landscape | [04-competitive-landscape.md](04-competitive-landscape.md) |
| 05 | Personas | [05-personas.md](05-personas.md) |
| 06 | Positioning | [06-positioning.md](06-positioning.md) + [POC worksheet](06-positioning-poc-worksheet.md) |
| 07 | Strategy | [07-strategy-matrix.md](07-strategy-matrix.md) |
| 08 | Opportunity scoring | [08-opportunity-scorecard.md](08-opportunity-scorecard.md) |
| 09 | Business case | [09-product-canvas.md](09-product-canvas.md) |
| 10 | Roadmap | [10-roadmap.md](10-roadmap.md) |
| 11 | Requirements (MRD) | [11-requirements.md](11-requirements.md) |
| 12 | Use scenarios | [12-use-scenarios.md](12-use-scenarios.md) |
| 13 | PRD | [13-prd.md](13-prd.md) |
| 14 | Release charter | [14-release-plan.md](14-release-plan.md) |
| 15 | Stakeholders | [15-stakeholder-communication.md](15-stakeholder-communication.md) |
| 16 | Launch | [16-launch-plan.md](16-launch-plan.md) |

## Owner's answers (2026-11-26)
- 4-10 friends tried it; their thoughts were not recorded. Which music app they use: not sure.
- zyan is 18 or older.
- **Plan:** build the first custom PCB ("PCB v1", AMOLED), advertise it, see if there's a market, and take
  pre-orders for **Flexchain V2**. Sell through friends and school, TikTok / Instagram, and an own website.
- Funding: PCBWay Future Innovators Program for the first PCB run; Apple Developer account after that.
  The program is for non-commercial student projects (resale generally excluded), so sponsored PCB v1
  boards stay demo units.
- Time: free time around school; no fixed hours, so no document gives fixed dates.
- Hardware today: 2 broken screens; a case that holds everything but needs work; a side button ordered,
  not attached; a new screen on the way; the 2.0" AMOLED still to order and test.

- **Timing (owner, 2026-11-26): no pre-orders or selling yet.** Focus now is a working PCB and a
  close-to-final design; growth and sales planning (14, 16) wait until then.
- Music source plan (owner, 2026-11-26): eventually read the cover from whatever the phone is playing
  (iOS and Android), with the Spotify sign-in kept as an extra connector. Platform limits: Android can read
  any player's now-playing and artwork once the user grants notification access; iOS lets an app read
  only the Music app (Apple Music / library), not Spotify, so Spotify on iPhone still needs the sign-in.

## The three things that decide whether Flexchain can be sold

1. **Spotify access (blocking).** Since 2025, Spotify only grants Web API extended access to registered
   organizations with a launched service and (reported) ~250k monthly users; since 9 March 2026,
   development-mode apps need Premium and allow **5 users per Client ID**. A sold keychain cannot ship
   with one shared Client ID. Options: each buyer creates their own Client ID (the app already has a
   Client ID override), add Apple Music / iOS-side sources, or a photo/GIF-first product.
   Sources: [Spotify quota modes](https://developer.spotify.com/documentation/web-api/concepts/quota-modes),
   [Spotify blog, Apr 2025](https://developer.spotify.com/blog/2025-04-15-updating-the-criteria-for-web-api-extended-access),
   [Spotify blog, Feb 2026](https://developer.spotify.com/blog/2026-02-06-update-on-developer-access-and-platform-security).
2. **Unit cost vs. price.** Target price $30-60 (max $100). Prototype-quantity parts already approach or
   pass that: 2.0" AMOLED $20.80, 2 GB SD NAND ~$39, plus module, power, battery, PCBA, case.
   See [09-product-canvas.md](09-product-canvas.md).
3. **Proof people outside the builder's circle will pay.** See the discovery plan in
   [01-market-problems.md](01-market-problems.md).

Visual dashboard of this dossier (charts, matrices, roadmap), private artifact:
https://claude.ai/artifact/JnASLR6YiTrAkKK1KtFGjz
