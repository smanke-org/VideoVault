#!/bin/bash
# Plays the part of a hijacked video reader: answers the app's side with garbage and near-misses. The app's side must survive all of it.
cd "$(dirname "$0")/.."; D=.build/fuzz; rm -rf $D; mkdir -p $D
cat > $D/reader.c <<'C'
#include "wire.h"
#include <IOSurface/IOSurface.h>
#include <CoreFoundation/CoreFoundation.h>
#include <time.h>
#define S 3
static uint32_t seed; static uint32_t rnd(void) { seed ^= seed << 13; seed ^= seed >> 17; return seed ^= seed << 5; }
static int64_t odd(void) { int64_t x[] = {0, 1, -1, 2, 3, 255, 256, 65536, INT32_MAX, INT32_MIN, INT64_MAX, INT64_MIN, 1 << 24, (1 << 24) + 1, CM_GONE, rnd()}; return x[rnd() % 16]; }
int main(void) {
  seed = (uint32_t)clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) ^ getpid() * 2654435761u; seed |= 1; CFBundleGetMainBundle();
  mach_port_array_t p; mach_msg_type_number_t n = 0; mach_ports_lookup(mach_task_self(), &p, &n); static uint8_t b[1 << 16]; uint64_t seq = 0;
  for (;;) {
    w_msg m; if (w_get(S, &m, sizeof m) || m.kind != W_CALL) return 0; for (size_t k = m.len; k;) { size_t c = k < sizeof b ? k : sizeof b; if (w_get(S, b, c)) return 0; k -= c; } int op = m.op;
    for (int k = rnd() % 4; k; k--) { w_msg q = {W_READ + rnd() % 3, rnd() % 3, odd(), rnd() % 4 ? rnd() % 3 : odd(), 0}; if (q.kind == W_WRITE) { q.a = rnd() % 2 ? 1 + rnd() % 4096 : (1 << 20) + 1 + rnd() % 9999; q.len = rnd() % 8 ? (q.a > 1 << 20 ? q.a : 0) : odd(); } w_put(S, &q, sizeof q); if (q.kind == W_WRITE && q.a > 1 << 20) for (int64_t k = q.a; k > 0; k -= sizeof b) w_put(S, b, k < sizeof b ? k : sizeof b); if (w_get(S, &q, sizeof q)) return 0; while (q.len) { size_t c = q.len < sizeof b ? q.len : sizeof b; if (w_get(S, b, c)) return 0; q.len -= c; } }
    for (size_t i = 0; i < 4096; i += 4) *(uint32_t *)(b + i) = rnd() % 3 ? (uint32_t)odd() : rnd();
    size_t len = rnd() % 4096; int64_t a = 0;
    if (rnd() % 5) switch (op) {   /* close to right, so the checks further in are reached too */
      case OP_PROBE: case OP_IMPORT: { w_info h = {rnd() % 4, rnd() % 2, 1 + rnd() % 2, rnd() % 3, rnd() % 5, *(double *)(b + 64)}; if (!(rnd() % 6)) h.ntracks = (int)odd(); memcpy(b, &h, sizeof h); len = sizeof h; int nt = h.ntracks & 3; cm_track *t = (void *)(b + len); for (int i = 0; i < nt; i++) { t[i].kind = rnd() % 5; t[i].place = (int)(rnd() % 4) - 1; } len += nt * sizeof(cm_track) + h.nchapters * sizeof(cm_chapter) + h.nkeyframes * 8; break; }
      case OP_OPEN: len = sizeof(w_opened) + rnd() % 200; break;
      case OP_SOUND: { w_sound h = {rnd() % 64, 1 + rnd() % 8, 48000, 3, NAN}; if (!(rnd() % 6)) h.frames = (int)odd(); memcpy(b, &h, sizeof h); len = sizeof h + (h.frames & 63) * h.channels * 4; break; }
      case OP_CAPTION: { w_caption h = {1, NAN, rnd() % 2, rnd() % 2, (int)odd(), (int)odd(), 1 + rnd() % 16, 1 + rnd() % 16, (int)odd(), (int)odd()}; if (!(rnd() % 6)) h.w = (int)odd(); memcpy(b, &h, sizeof h); len = sizeof h + (size_t)(h.w & 15) * (h.h & 15) * 4; break; }
      case OP_INFO: { w_streams h = {.level = (int)odd(), .n = rnd() % 5}; memset(h.video, 'x', 64); h.video[rnd() % 64] = '"'; memcpy(b, &h, sizeof h); len = sizeof h + h.n * sizeof(cm_out_track); break; }
      case OP_PICTURE: {
        int w = 16 << rnd() % 4, h = 16; OSType f[] = {'420v', 'x420', 'BGRA', 0}; int ft = f[rnd() % 4]; CFMutableDictionaryRef d = CFDictionaryCreateMutable(0, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks); int v[] = {w, h, ft, 4}; CFStringRef k[] = {kIOSurfaceWidth, kIOSurfaceHeight, kIOSurfacePixelFormat, kIOSurfaceBytesPerElement}; for (int i = 0; i < 4; i++) { CFNumberRef x = CFNumberCreate(0, kCFNumberIntType, v + i); CFDictionarySetValue(d, k[i], x); CFRelease(x); }
        IOSurfaceRef s = IOSurfaceCreate(d); w_picture q = {NAN, 1e300, w, h, ft, ++seq}; if (!(rnd() % 6)) q.w = (int)odd();
        if (s && rnd() % 6) { w_surface z = {.h = {MACH_MSGH_BITS_COMPLEX | MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0), sizeof z, p[0]}, .body = {1}, .surface = {.name = rnd() % 5 ? IOSurfaceCreateMachPort(s) : mach_task_self(), .disposition = rnd() % 5 ? MACH_MSG_TYPE_COPY_SEND : MACH_MSG_TYPE_COPY_SEND, .type = MACH_MSG_PORT_DESCRIPTOR}, .seq = rnd() % 8 ? seq : 9}; mach_msg(&z.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof z, 0, 0, 100, 0); }
        memcpy(b, &q, sizeof q); len = sizeof q + W_LABELS * sizeof(w_label); w_label *l = (void *)(b + sizeof q); for (int i = 0; i < W_LABELS; i++) { l[i].kind = rnd() % 5; l[i].len = rnd() % 4 ? rnd() % 63 : 255; } break; }
    }
    if (!(rnd() % 12)) a = odd(); if (!(rnd() % 30)) _exit(3);
    w_msg q = {W_DONE, 0, a, 0, rnd() % 25 ? len : (uint64_t)odd()}; if (!(rnd() % 40)) q.kind = (uint32_t)odd(); w_put(S, &q, sizeof q); w_put(S, b, len);
  }
}
C
cat > $D/app.c <<'C'
#include "CMedia.h"
#include <assert.h>
#include <dispatch/dispatch.h>
#include <math.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
static int rd(void *c, uint8_t *b, int n) { int k = n < 5000 ? n : 5000; memset(b, 7, k); return k; } static int wr(void *c, const uint8_t *b, int n) { volatile uint8_t x = 0; for (int i = 0; i < n; i++) x ^= b[i]; return n; } static int64_t sk(void *c, int64_t o, int w) { return o; }
static void track(cm_track *t) { assert(t->kind >= 0 && t->kind <= 3 && t->place >= -1 && t->place <= 1 && isfinite(t->fps) && strlen(t->title) < 256 && strlen(t->codec) < 32); }
int main(int c, char **v) {
  cm_patience(50); double end = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9 + atof(v[1]); static long good[9], all;
  dispatch_apply(6, DISPATCH_APPLY_AUTO, ^(size_t z) {
    long g[9] = {0}, n = 0;
    while (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9 < end) { n++;
      cm_pool *p = cm_pool_new(0); cm_io io = {0, rd, wr, sk, p}; cm_info i; cm_src s = {0, "x.mkv", p};
      if (cm_probe(s, &i) >= 0) { g[0]++; for (int k = 0; k < i.ntracks; k++) track(&i.tracks[k]); if (cm_import(s, io, io, 0, &i) >= 0) g[1]++; for (int k = 0; k < i.nkeyframes; k++) assert(isfinite(i.keyframes[k])); cm_verify(io, 0, &i); } cm_info_free(&i);
      cm_dec *d; if (!cm_dec_open(io, 0, 0, &d)) { g[2]++; assert(isfinite(cm_dec_aspect(d)) && cm_dec_rotation(d) % 90 == 0); if (cm_dec_styles(d)) strlen(cm_dec_styles(d));
        cm_sound q = {0}; for (int k = 0; k < 4; k++) { CVPixelBufferRef b; double a, e; if (!cm_dec_picture(d, &b, &a, &e)) { g[3]++; assert(isfinite(a) && e <= 3600); CVPixelBufferLockBaseAddress(b, 1); CVPixelBufferUnlockBaseAddress(b, 1); CVPixelBufferRelease(b); }
          if (!cm_dec_sound(d, &q)) { g[4]++; volatile float x = 0; for (int y = 0; y < q.frames * q.channels; y++) x += q.data[y]; assert(isfinite(q.pts)); }
          cm_caption t; if (!cm_dec_caption(d, &t)) { g[5]++; if (t.text) strlen(t.text); if (t.bgra) wr(0, t.bgra, t.w * t.h * 4); assert(isfinite(t.end) && t.x + t.w >= 0); cm_caption_free(&t); } cm_dec_seek(d, 1); } cm_sound_free(&q); cm_dec_close(d); }
      char name[64]; int l, na; cm_out_track t[32]; if (cm_out_info(io, name, &l, t, 32, &na) >= 0) { g[6]++; assert(!strchr(name, '"') && strlen(name) < 64); } cm_buf b = {0}; if (cm_out_copy(io, 0, 0, 0, 0, 1, &b) >= 0) { g[7]++; wr(0, b.data, b.size); } cm_buf_free(&b); cm_pool_free(p); }
    __sync_fetch_and_add(&all, n); for (int k = 0; k < 9; k++) __sync_fetch_and_add(&good[k], g[k]);
  });
  printf("survived %ld rounds; answers accepted: probe %ld import %ld open %ld picture %ld sound %ld caption %ld streams %ld piece %ld\n", all, good[0], good[1], good[2], good[3], good[4], good[5], good[6], good[7]); return 0;
}
C
F="-ISources/CMedia -ISources/CMedia/include -DDEBUG -w -g -framework CoreFoundation -framework CoreVideo -framework IOSurface"
clang $D/reader.c $F -O1 -o $D/VideoVaultReader && clang $D/app.c Sources/CMedia/client.c $F -O1 -fsanitize=address,undefined -fno-sanitize-recover=undefined -o $D/app || exit 1
$D/app "${1:-20}" 2>&1 | tail -${2:-25}; exit ${PIPESTATUS[0]}
