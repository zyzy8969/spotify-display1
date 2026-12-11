// Golden harness for the shared transition core (SpotifyDisplay.swiftpm/Sources/TransitionsCore).
//
// Runs every transition index with fixed seeds and speeds into an in-memory 240x240 panel and prints, per run:
//   index seed speed drawn frames hash virtualMs cpuUs worstStepCpuUs pixelCalls bitmapCalls bitmapPixels endsOnNew oob
// `hash` folds the whole panel at every pause (waitUs) and at the end, so two builds of the core draw the same
// thing step for step only if their hashes match. CI builds this twice (the core at a fixed base commit and at
// HEAD) and fails if a drawing column differs (tools/txbench/compare.py). CPU columns are for ranking only.
//
// Build: g++ -O2 -std=c++17 -I <core>/include -include tools/txbench/hook.h '-DTX_FRAME_HOOK()=tx_bench_frame()'
//        harness.cpp <core>/transitions_core.cpp -o txbench
#include "transitions_core.h"

#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>

namespace {

constexpr int W = TX_WIDTH, H = TX_HEIGHT;

struct Panel {
  uint16_t fb[W * H];
  uint64_t hash = 1469598103934665603ULL;
  uint64_t frames = 0;
  uint64_t virtualUs = 0;
  uint64_t pixelCalls = 0, bitmapCalls = 0, bitmapPixels = 0;
  std::chrono::steady_clock::time_point stepStart;
  uint64_t cpuUs = 0, worstStepUs = 0;
  bool outOfBounds = false;

  void fold() {
    const uint8_t* p = reinterpret_cast<const uint8_t*>(fb);
    uint64_t h = hash;
    for (size_t i = 0; i < sizeof fb; i++) { h ^= p[i]; h *= 1099511628211ULL; }
    hash = h;
    frames++;
  }
  void endStep() {
    const auto now = std::chrono::steady_clock::now();
    const uint64_t us = (uint64_t)std::chrono::duration_cast<std::chrono::microseconds>(now - stepStart).count();
    cpuUs += us;
    if (us > worstStepUs) worstStepUs = us;
  }
};

Panel* P = nullptr;

void hBitmap(void*, int16_t x, int16_t y, const uint16_t* px, int16_t w, int16_t h) {
  P->bitmapCalls++;
  for (int r = 0; r < h; r++) {
    for (int c = 0; c < w; c++) {
      const int X = x + c, Y = y + r;
      if (X < 0 || Y < 0 || X >= W || Y >= H) { P->outOfBounds = true; continue; }
      P->fb[Y * W + X] = px[r * w + c];
      P->bitmapPixels++;
    }
  }
}
void hPixel(void*, int16_t x, int16_t y, uint16_t c) {
  P->pixelCalls++;
  if (x < 0 || y < 0 || x >= W || y >= H) { P->outOfBounds = true; return; }
  P->fb[y * W + x] = c;
}
void hWait(void*, uint32_t us) {
  P->endStep();
  P->virtualUs += us;
  P->fold();
  P->stepStart = std::chrono::steady_clock::now();
}
void* hAlloc(void*, size_t n) { return malloc(n); }

}  // namespace

// Called by the core after every composed frame push (TX_FRAME_HOOK, built with -DTX_FRAME_HOOK()=tx_bench_frame()).
// A composed transition has no pauses, so this is where its frames are compared; its CPU per frame is the work
// before each push (the panel then costs ~23 ms per full frame on the board).
extern "C" void tx_bench_frame() {
  P->endStep();
  P->fold();
  P->stepStart = std::chrono::steady_clock::now();
}

namespace {

const TxPanel PANEL = { nullptr, hBitmap, hPixel, hWait, hAlloc };

// Two different, detailed pictures, so every transition moves real content: gradients, edges, noise.
void makeFrame(uint16_t* f, uint32_t seed) {
  uint32_t s = seed;
  for (int y = 0; y < H; y++) {
    for (int x = 0; x < W; x++) {
      s ^= s << 13; s ^= s >> 17; s ^= s << 5;
      const int r = ((x * 31) / W + (int)((s >> 3) & 3)) & 31;
      const int g = ((y * 63) / H + (((x / 20 + y / 20) & 1) ? 20 : 0)) & 63;
      const int b = (((x ^ y) >> 3) + (int)(s & 7)) & 31;
      f[y * W + x] = (uint16_t)((r << 11) | (g << 5) | b);
    }
  }
}

}  // namespace

int main() {
  static uint16_t oldF[W * H], newF[W * H], compose[W * H];
  static Panel panel;
  P = &panel;
  const uint32_t seeds[] = { 1u, 12345u, 0xDEADBEEFu };
  const float speeds[] = { 1.0f, 2.0f, 0.5f };
  makeFrame(oldF, 0xA5A5A5A5u);
  makeFrame(newF, 0x13579BDFu);
  bool bad = false;
  for (float speed : speeds) {
    tx_set_speed(speed);
    // Every index, plus garbled ones a bad message could carry (must fall back, never crash or draw outside).
    int indices[TRANSITION_COUNT + 4];
    int nIdx = 0;
    for (int t = 0; t < TRANSITION_COUNT; t++) indices[nIdx++] = t;
    indices[nIdx++] = -1;
    indices[nIdx++] = TRANSITION_COUNT;
    indices[nIdx++] = 255;
    indices[nIdx++] = 100000;
    for (int k = 0; k < nIdx; k++) {
      const int t = indices[k];
      for (uint32_t seed : seeds) {
        panel = Panel();
        memcpy(panel.fb, oldF, sizeof panel.fb);  // the old cover is on the panel
        memset(compose, 0, sizeof compose);
        panel.stepStart = std::chrono::steady_clock::now();
        const int drawn = tx_run(&PANEL, t, oldF, newF, compose, seed);
        panel.endStep();
        panel.fold();  // the final picture
        const bool endsOnNew = memcmp(panel.fb, newF, sizeof panel.fb) == 0;
        printf("%d %u %.2f %d %llu %016llx %llu %llu %llu %llu %llu %llu %d %d\n", t, seed, speed, drawn,
               (unsigned long long)panel.frames, (unsigned long long)panel.hash,
               (unsigned long long)(panel.virtualUs / 1000), (unsigned long long)panel.cpuUs,
               (unsigned long long)panel.worstStepUs, (unsigned long long)panel.pixelCalls,
               (unsigned long long)panel.bitmapCalls, (unsigned long long)panel.bitmapPixels, endsOnNew ? 1 : 0,
               panel.outOfBounds ? 1 : 0);
        if (panel.outOfBounds) bad = true;
      }
    }
  }
  return bad ? 2 : 0;
}
