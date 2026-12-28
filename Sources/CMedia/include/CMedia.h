#pragma once
#include <stdint.h>
#include <stddef.h>

/// Callbacks that stand in for a file, so decrypted data never needs one. Each returns a negative number to stop.
typedef struct {
  void *ctx;
  int (*read)(void *, uint8_t *, int);
  int (*write)(void *, const uint8_t *, int);
  int64_t (*seek)(void *, int64_t, int);
  struct cm_pool *pool;  ///< whose readers to use, or null for a new one each time
} cm_io;

/// Video files are only ever parsed by VideoVaultReader, a separate sandboxed process that never has a key. These functions ask it.
/// A pool keeps a few readers running for one video. They're never shared between videos.
typedef struct cm_pool cm_pool;
cm_pool *cm_pool_new(int encodes);   ///< `encodes`: cm_out_video will be used
void cm_pool_free(cm_pool *p);
#define CM_GONE (-77003)   ///< the reader crashed, or said something it shouldn't
/// Asks a reader to break out: to open `file`, reach the network, start a program and so on. 0 when nothing worked.
int cm_reader_escapes(const char *file);
#ifdef DEBUG
void cm_patience(int ms);   ///< how long a silent reader is waited for
#endif
/// An original, opened by the app for reading, or one that came in encrypted and is read through `io` (then fd is -1). `name` only carries the file extension, as a hint.
typedef struct { int fd; const char *name; cm_pool *pool; cm_io io; } cm_src;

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
int cm_probe(cm_src src, cm_info *info);
/// Copies every track untouched: video and audio through `out`, subtitles and fonts through `companion`.
/// `info` comes from cm_probe; this fills in keyframes, packet counts and hashes.
/// `extra_delay` is raised by the caller when CM_REORDER comes back.
int cm_import(cm_src src, cm_io out, cm_io companion, int extra_delay, cm_info *info);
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


// MARK: Streaming to other devices: short pieces of MP4, made in memory when asked for.

typedef struct { uint8_t *data; int size; } cm_buf;
void cm_buf_free(cm_buf *b);
typedef struct {
  char codec[64];        ///< as playlists name it, or empty when players can't take the track as it is
  int channels, rate;
  double start, end;
} cm_out_track;
/// What can be sent untouched. `audio` has room for `max` tracks.
int cm_out_info(cm_io in, char video[64], int *level, cm_out_track *audio, int max, int *naudio);
/// Untouched packets of the nth track from t0 up to t1. Video has to be cut at keyframes. `init` returns the header alone.
int cm_out_copy(cm_io in, int kind, int n, int init, double t0, double t1, cm_buf *out);
/// Converted to HEVC at w by h, upright and with square pixels. `ten` asks for 10 bits, `sdr` for standard range.
int cm_out_video(cm_io in, int init, double t0, double t1, int w, int h, int64_t bitrate, double fps, int ten, int sdr, cm_buf *out);
/// Converted to FLAC, or to stereo AAC, for samples s0 up to s1 at `rate`.
int cm_out_audio(cm_io in, int n, int aac, int channels, int rate, int init, int64_t s0, int64_t s1, cm_buf *out);
