# L2CAP spike: verdict (2026-12-04)

**Question.** With the iOS app closed, can an L2CAP channel move a cover faster than GATT writes
(13-16 KB/s closed, 43-55 KB/s open; owner's logs, BLE 1.29)?

**Answer: yes, ~4-5x, as long as the board keeps waking the app with GATT notifies.**

| Run (app build) | App open | App closed (phone locked) |
|---|---|---|
| 132, ACK on the channel | 76 KB/s (32 rounds) | 77 KB/s, 8 rounds, then **stalled** until the app was reopened |
| 134, ACK + 450 ms heartbeat as GATT notifies | 76 KB/s (9 rounds) | **68 KB/s, 141 rounds, ~60 s, no stalls** |

30,000-byte rounds, 15 ms interval, 2M PHY, iOS L2CAP SDU 1172-1251 B, NimBLE-Arduino 2.6.0 on Arduino
core 2.0.17 (Bluedroid in the core has no LE CoC API).

**What it means for the real build.**
- Data arriving on an L2CAP channel does not wake a suspended iOS app; a GATT notify does. Keep the
  Message characteristic's notifies (HB, a done/ACK notify) as the wake source and push the payload through
  the channel's output stream on each wake.
- The real firmware would have to move from Bluedroid (`BLEDevice`) to NimBLE-Arduino for LE CoC: every
  callback class and the GATT table in `src/main.cpp` change API. That plus an L2CAP cover path in
  `BLEManager` is a BLE protocol change (new major version), with GATT image writes kept as the fallback.

Code: this folder (board) and `L2CAPSpike.swift` + the Settings row (app) on branch `spike/l2cap`.
