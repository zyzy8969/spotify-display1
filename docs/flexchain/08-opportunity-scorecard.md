# Opportunity Scorecard — Flexchain

**Company:** Independent (no company yet)  ·  **Feature / Product:** Flexchain
**Author:** zyan  ·  **Date created:** 2026-11-26  ·  **Version:** 1.0
**Scale:** 1 = Least Favorable → 5 = Most Favorable

> Inherited caveat ([01](01-market-problems.md)): "Impact to buyers" scores are judgement, not measured demand.

| Opportunity | Distinctive Competencies | Competitive Landscape | Investment Level | Impact to Buyers/Users | Total | Rank |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: |
| A. Music keychain, buyer uses own Spotify access | 5 | 4 | 4 | 3 | **16** | 1 |
| F. Maker edition: devkit + printed case + app, small batch | 4 | 3 | 5 | 3 | **15** | 2 |
| C. Multi-source music (add Apple Music) | 4 | 4 | 2 | 4 | **14** | 3 |
| E. V2 premium AMOLED keychain | 3 | 4 | 1 | 4 | 12 | 4= |
| D. Peer-to-peer "music similarity score" | 3 | 5 | 2 | 2 | 12 | 4= |
| B. Photo/GIF-first keychain (music optional) | 2 | 1 | 5 | 3 | 11 | 6 |

## Rationale (evidence behind each score)
### A. Music keychain, buyer uses own Spotify access
- **DC (5):** uses all three competencies (auto-follow, cache speed, transitions).
- **CL (4):** no listed keychain links to music; DIY projects exist but aren't products.
- **Inv (4):** working today; needs a guided "create your Spotify app" setup screen (the Client ID override exists).
- **Impact (3):** strong when it works, but setup is technical and Spotify dev mode requires Premium.

### F. Maker edition
- **DC (4):** same software; makers tolerate setup.  **CL (3):** makers can DIY.  **Inv (5):** existing devkit + printed case.  **Impact (3):** small audience, but the cheapest real-money test.

### C. Multi-source music (Apple Music)
- **DC (4):** same pipeline, new source.  **CL (4):** still unique.  **Inv (2):** MusicKit, Apple Developer Program ($99/yr), entitlement review; Apple Music now-playing access needs checking.  **Impact (4):** removes the Spotify-only and 5-user limits for Apple Music users.

### E. V2 premium AMOLED keychain
- **DC (3):** competency 4 not provable yet.  **CL (4):** nothing similar at a keychain size.  **Inv (1):** custom PCB, turnkey PCBA, certification, aluminium case.  **Impact (4):** "a real product".

### D. Peer-to-peer similarity score
- **DC (3)**, **CL (5)**, **Inv (2)**: firmware BLE-central or ESP-NOW work.  **Impact (2):** only useful when many people own one.

### B. Photo/GIF-first
- **DC (2):** photos/GIFs are table stakes.  **CL (1):** $25 badge pins.  **Inv (5):** built.  **Impact (3).**

## Recommendation
Scores alone favour **A + F** (a cheap devkit batch). **Owner's decision (2026-11-26):** skip the devkit
batch; build PCB v1 (E's prototype tier) as the demo and test demand with **V2 pre-orders**. That keeps
**A** (buyers connect their own Spotify access) as the music plan, starts **C** (Apple Music) once the
reservation survey shows the music-app split, and turns **E** into the product. Cost: E is the lowest
investment score (1), so keep PCB v1 cheap (student program, prototype tier) and take refundable
deposits, not full payment, until the V2 unit cost is known. D and B wait.
