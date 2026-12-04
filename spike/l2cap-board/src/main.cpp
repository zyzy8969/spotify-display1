// PROTOTYPE (branch spike/l2cap, throwaway). Question: with the iOS app in the background, does an L2CAP
// channel move a 30 KB cover faster than GATT writes (~13-16 KB/s, owner's log 2026-12-04; 43-55 KB/s with
// the app open)? This replaces the real firmware only while testing: flash it, run the app's test
// (Settings > Advanced > L2CAP test), read the serial lines, flash the real firmware back.
//
// Test protocol (app -> board over L2CAP PSM 150): u32 LE length, then that many bytes. When all have
// arrived the board answers on the channel with 0xAC + u32 LE milliseconds (first byte to last byte), and
// prints one line per round on serial.

#include <Arduino.h>
#include <NimBLEDevice.h>

static const uint16_t PSM = 150;
static const uint16_t COC_MTU = 5000;  // L2CAP SDU size the board accepts (like the library's example)
#define SERVICE_UUID "dcbc7255-1e9e-49a0-a360-b0430b6c6905"
#define PSM_CHAR_UUID "371a55c8-f251-4ad2-90b3-c7c195b049be"
// Round-done notify (0xAC + u32 ms) and a 450 ms heartbeat (0x48 'H'), like the real firmware's Message
// characteristic: a GATT notify wakes a suspended iOS app, L2CAP data does not (owner's test, build 133).
#define NOTIFY_CHAR_UUID "a3c87500-8ed3-4bdf-8a39-a01bebede295"
static NimBLECharacteristic* notifyChar = nullptr;

// Written by the NimBLE host task, read by loop().
static volatile uint32_t expected = 0;     // payload length of this round (0 = waiting for a header)
static volatile uint32_t received = 0;     // payload bytes of this round
static volatile uint32_t firstMs = 0, lastMs = 0;
static volatile bool roundDone = false;
static volatile uint32_t doneBytes = 0, doneMs = 0;
static volatile uint32_t sdus = 0;         // L2CAP SDUs (onRead calls) this round
static uint8_t hdr[4];
static uint8_t hdrHave = 0;
static NimBLEL2CAPChannel* chan = nullptr;
static uint32_t roundNo = 0;

class ChanCb : public NimBLEL2CAPChannelCallbacks {
  void onConnect(NimBLEL2CAPChannel* c, uint16_t mtu) override {
    chan = c;
    expected = received = 0;
    hdrHave = 0;
    Serial.printf("SPIKE: L2CAP channel open, peer MTU %u\n", (unsigned)mtu);
  }
  void onRead(NimBLEL2CAPChannel* c, std::vector<uint8_t>& data) override {
    size_t i = 0;
    sdus++;
    while (i < data.size()) {
      if (expected == 0) {  // header bytes
        hdr[hdrHave++] = data[i++];
        if (hdrHave == 4) {
          expected = hdr[0] | (hdr[1] << 8) | (hdr[2] << 16) | ((uint32_t)hdr[3] << 24);
          received = 0;
          hdrHave = 0;
          firstMs = millis();
        }
        continue;
      }
      const uint32_t take = min((uint32_t)(data.size() - i), expected - received);
      received += take;
      i += take;
      lastMs = millis();
      if (received == expected) {
        doneBytes = expected;
        doneMs = lastMs - firstMs;
        expected = 0;
        roundDone = true;
      }
    }
  }
  void onDisconnect(NimBLEL2CAPChannel* c) override {
    chan = nullptr;
    Serial.println("SPIKE: L2CAP channel closed");
  }
} chanCb;

class ServerCb : public NimBLEServerCallbacks {
  void onConnect(NimBLEServer* s, NimBLEConnInfo& info) override {
    Serial.println("SPIKE: phone connected");
    s->setDataLen(info.getConnHandle(), 251);
    s->updateConnParams(info.getConnHandle(), 12, 12, 0, 400);  // 15 ms, like the real firmware
  }
  void onDisconnect(NimBLEServer* s, NimBLEConnInfo& info, int reason) override {
    Serial.printf("SPIKE: phone disconnected (%d)\n", reason);
    NimBLEDevice::startAdvertising();
  }
  void onConnParamsUpdate(NimBLEConnInfo& info) override {
    Serial.printf("SPIKE: interval %.2f ms\n", info.getConnInterval() * 1.25f);
  }
} serverCb;

void setup() {
  Serial.begin(921600);
  delay(200);
  Serial.println("\n=== L2CAP SPIKE (prototype firmware, not the real one) ===");
  NimBLEDevice::init("L2CAP");  // short: flags + 128-bit UUID + name must fit 31 bytes
  NimBLEDevice::setMTU(BLE_ATT_MTU_MAX);
  NimBLEDevice::setDefaultPhy(BLE_GAP_LE_PHY_2M_MASK, BLE_GAP_LE_PHY_2M_MASK);
  NimBLEDevice::createL2CAPServer()->createService(PSM, COC_MTU, &chanCb);
  NimBLEServer* server = NimBLEDevice::createServer();
  server->setCallbacks(&serverCb);
  NimBLEService* svc = server->createService(SERVICE_UUID);
  svc->createCharacteristic(PSM_CHAR_UUID, NIMBLE_PROPERTY::READ)->setValue(PSM);
  notifyChar = svc->createCharacteristic(NOTIFY_CHAR_UUID, NIMBLE_PROPERTY::NOTIFY);
  svc->start();
  NimBLEAdvertising* adv = NimBLEDevice::getAdvertising();
  adv->addServiceUUID(SERVICE_UUID);
  adv->setName("L2CAP");
  adv->enableScanResponse(true);
  NimBLEDevice::startAdvertising();
  Serial.printf("SPIKE: advertising as 'L2CAP', PSM %u\n", (unsigned)PSM);
}

void loop() {
  if (roundDone) {
    roundDone = false;
    roundNo++;
    const uint32_t bytes = doneBytes, ms = doneMs, n = sdus;
    sdus = 0;
    Serial.printf("SPIKE round %lu: %lu bytes in %lu ms (%lu KB/s), %lu SDUs\n", (unsigned long)roundNo,
                  (unsigned long)bytes, (unsigned long)ms,
                  ms ? (unsigned long)(bytes * 1000UL / 1024UL / ms) : 0UL, (unsigned long)n);
    uint8_t ack[5] = {0xAC, (uint8_t)ms, (uint8_t)(ms >> 8), (uint8_t)(ms >> 16), (uint8_t)(ms >> 24)};
    notifyChar->setValue(ack, 5);
    notifyChar->notify();
  }
  static unsigned long lastHb = 0;
  if (millis() - lastHb >= 450) {
    lastHb = millis();
    const uint8_t hb = 0x48;
    notifyChar->setValue(&hb, 1);
    notifyChar->notify();
  }
  delay(2);
}
