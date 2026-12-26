#pragma once
#include <stdint.h>
typedef struct { void *ctx;
  int (*read)(void*, uint8_t*, int); int (*write)(void*, const uint8_t*, int); int64_t (*seek)(void*, int64_t, int); } cm_io;
typedef struct { uint8_t *data; int size; } cm_buf;
void cm_free(cm_buf *b);
const char *cm_err(int e);
/// Copies video and audio untouched from any container into MP4 through `out`.
/// Also returns the display time of every keyframe.
int cm_import(const char *src, cm_io out, double *keys, int max, int *nkeys, double *duration);
/// Codec name of audio track n, or "".
int cm_audio_codec(cm_io in, int n, char *out, int cap);
/// One HLS piece. init=1 returns only the init segment. height=0 copies the video, otherwise converts to that height.
int cm_video(cm_io in, int init, double t0, double t1, int height, int64_t bitrate, int sdr, cm_buf *out);
/// Audio converted to FLAC (exact), or stereo AAC for slow links. Segment = samples [s0, s1), both multiples of 4096.
int cm_audio(cm_io in, int track, int aac, int init, int64_t s0, int64_t s1, cm_buf *out);
void cm_quiet(void);
