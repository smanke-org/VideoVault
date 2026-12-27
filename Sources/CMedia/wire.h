// What the app and its video reader say to each other over a private socket. Both are built together, so structs travel as they are.
#pragma once
#include <CoreVideo/CoreVideo.h>
#include <errno.h>
#include <mach/mach.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>
#include "CMedia.h"

enum { W_CALL = 1, W_REPLY, W_READ, W_WRITE, W_SEEK, W_DONE };
enum { OP_PROBE = 1, OP_IMPORT, OP_VERIFY, OP_OPEN, OP_SEEK_TO, OP_PICTURE, OP_SOUND, OP_CAPTION, OP_CLOSE, OP_INFO, OP_COPY, OP_VIDEO, OP_AUDIO, OP_SELFTEST };
typedef struct { uint32_t kind, op; int64_t a, b; uint64_t len; } w_msg;
typedef struct { int32_t i[8]; int64_t l[2]; double d[3]; char name[32]; } w_args;
typedef struct { int32_t container, has_companion, ntracks, nchapters, nkeyframes; double duration; } w_info;
typedef struct { double pts, duration; int32_t w, h; uint32_t format; uint64_t seq; } w_picture;   // then its labels
typedef struct { int32_t frames, channels, rate; uint32_t mask; double pts; } w_sound;             // then the samples
typedef struct { double start, end; int32_t has_text, has_picture, x, y, w, h, canvas_w, canvas_h; } w_caption;   // then the text or the picture
typedef struct { double aspect; int32_t rotation; } w_opened;                                      // then the styles
typedef struct { char video[64]; int32_t level, n; } w_streams;                                    // then the audio tracks
#define W_LABELS 8
typedef struct { uint8_t kind, len; uint8_t v[62]; } w_label;   // 0 none, 1 text, 2 data, 3 two numbers
typedef struct { mach_msg_header_t h; mach_msg_body_t body; mach_msg_port_descriptor_t surface; uint64_t seq; } w_surface;
#define W_BIG (1u << 24)   // the most one read or write may ask for
#define W_SHARED (1u << 20) // the data of reads and writes up to this size goes through memory both sides have, not the socket. The app copies it out before looking at it.

static inline CFStringRef w_label_key(int i) {
  CFStringRef k[W_LABELS] = {kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey, kCVImageBufferYCbCrMatrixKey, kCVImageBufferChromaLocationTopFieldKey, kCVImageBufferMasteringDisplayColorVolumeKey, kCVImageBufferContentLightLevelInfoKey, kCVImageBufferAmbientViewingEnvironmentKey, kCVImageBufferPixelAspectRatioKey};
  return k[i];
}
static inline int w_put(int s, const void *p, size_t n) { const char *c = p; while (n) { ssize_t r = write(s, c, n); if (r < 0 && errno == EINTR) continue; if (r <= 0) return -1; c += r; n -= r; } return 0; }
static inline int w_get(int s, void *p, size_t n) { char *c = p; while (n) { ssize_t r = read(s, c, n); if (r < 0 && errno == EINTR) continue; if (r <= 0) return -1; c += r; n -= r; } return 0; }
