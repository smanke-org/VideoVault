#pragma once
#include <stdint.h>
#include <stddef.h>

/// Callbacks that stand in for a file, so decrypted data never needs one. Each returns a negative number to stop.
typedef struct {
  void *ctx;
  int (*read)(void *, uint8_t *, int);
  int (*write)(void *, const uint8_t *, int);
  int64_t (*seek)(void *, int64_t, int);
} cm_io;

enum { CM_VIDEO = 0, CM_AUDIO = 1, CM_SUBTITLE = 2, CM_FONT = 3 };
enum { CM_NOT_STORED = -1, CM_MAIN = 0, CM_COMPANION = 1 };
enum { CM_MP4 = 0, CM_MOV = 1, CM_MKV = 2 };

typedef struct {
  int source;            ///< stream number in the source file
  int kind, place;       ///< CM_VIDEO..., CM_NOT_STORED...
  char codec[32], profile[48], language[16], title[256];
  int width, height, channels, sample_rate, bit_depth;
  int hdr;               ///< 0 SDR, 1 PQ (HDR10), 2 HLG
  int dolby_vision;      ///< profile, or 0
  double fps;
  int is_default, is_forced;
  int64_t packets;
  uint8_t hash[32];      ///< of the coded data itself, without the container's framing
} cm_track;

typedef struct { double start, end; char title[256]; } cm_chapter;

typedef struct {
  int container;         ///< CM_MP4...
  int has_companion;
  double duration;
  cm_track *tracks; int ntracks;
  cm_chapter *chapters; int nchapters;
  double *keyframes; int nkeyframes;
} cm_info;

const char *cm_err(int e);
void cm_quiet(void);
void cm_info_free(cm_info *i);

/// Reads the tracks and chooses where each will be stored. Copies nothing.
int cm_probe(const char *src, cm_info *info);
/// Copies every track untouched: video and audio through `out`, subtitles and fonts through `companion`.
/// `info` comes from cm_probe; this fills in keyframes, packet counts and hashes.
/// `extra_delay` is raised by the caller when CM_REORDER comes back.
int cm_import(const char *src, cm_io out, cm_io companion, int extra_delay, cm_info *info);
#define CM_REORDER (-77001)
/// Reads a stored file back and compares every track with the hashes made from the source.
int cm_verify(cm_io in, int place, const cm_info *info);
#define CM_MISMATCH (-77002)

/// Argon2id. Returns 1 on success.
int cm_argon2id(const uint8_t *pw, size_t pwlen, const uint8_t *salt, size_t saltlen, uint32_t mem_kib, uint32_t passes, uint8_t *out, size_t outlen);


// MARK: Playback. One decoder reads one track; nothing decoded ever leaves memory.

#include <CoreVideo/CoreVideo.h>
typedef struct cm_dec cm_dec;
/// Opens the nth track of a kind. `io` is copied; its ctx has to stay alive until cm_dec_close.
int cm_dec_open(cm_io io, int kind, int n, cm_dec **out);
void cm_dec_close(cm_dec *d);
/// Goes to the last point at or before `t` where decoding can start. Frames before `t` still come out.
int cm_dec_seek(cm_dec *d, double t);
/// Clockwise degrees the picture has to be turned.
int cm_dec_rotation(cm_dec *d);
/// Width divided by height as shown, before turning.
double cm_dec_aspect(cm_dec *d);
/// Next picture: 0, 1 at the end, or an error. The caller releases it.
int cm_dec_picture(cm_dec *d, CVPixelBufferRef *out, double *pts, double *duration);
typedef struct { float *data; int cap, frames, channels, rate; uint32_t mask; double pts; } cm_sound;
/// Next piece of sound as interleaved floats: 0, 1 at the end, or an error. The buffer is reused; free it with cm_sound_free.
int cm_dec_sound(cm_dec *d, cm_sound *s);
void cm_sound_free(cm_sound *s);
typedef struct {
  double start, end;     ///< end < 0: until the next one
  char *text;            ///< an ASS event line, or null
  uint8_t *bgra; int x, y, w, h;   ///< a picture, or null. Premultiplied.
  int canvas_w, canvas_h;
} cm_caption;
/// Next subtitle: 0, 1 at the end, or an error. A caption with neither text nor picture clears the screen.
int cm_dec_caption(cm_dec *d, cm_caption *c);
void cm_caption_free(cm_caption *c);
/// The ASS header with its styles, or null.
const char *cm_dec_styles(cm_dec *d);
