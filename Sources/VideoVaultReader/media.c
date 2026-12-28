#include "CMedia.h"
#include <libavformat/avformat.h>
#include <libavcodec/avcodec.h>
#include <libavutil/avstring.h>
#include <libavutil/dovi_meta.h>
#include <libavutil/pixdesc.h>
#include <CommonCrypto/CommonDigest.h>
#include <errno.h>
#include <sys/stat.h>
#include <unistd.h>

#define CK(x) do { if ((r = (x)) < 0) goto end; } while (0)
void cm_quiet(void) { av_log_set_level(AV_LOG_QUIET); }   /* messages can contain file names */
const char *cm_err(int e) {
  static _Thread_local char b[128];
  if (e == CM_REORDER) return "frame order could not be rebuilt";
  if (e == CM_MISMATCH) return "the stored copy does not match the original";
  av_strerror(e, b, sizeof b); return b;
}
static int rd(void *o, uint8_t *b, int n) { cm_io *i = o; int r = i->read(i->ctx, b, n); return r == 0 ? AVERROR_EOF : r < 0 ? AVERROR(EIO) : r; }
static int wr(void *o, const uint8_t *b, int n) { cm_io *i = o; int r = i->write(i->ctx, b, n); return r < 0 ? AVERROR(EIO) : r; }
static int64_t sk(void *o, int64_t p, int w) { cm_io *i = o; return i->seek(i->ctx, p, w & ~AVSEEK_FORCE); }

void cm_info_free(cm_info *i) { av_freep(&i->tracks); av_freep(&i->chapters); av_freep(&i->keyframes); i->ntracks = i->nchapters = i->nkeyframes = 0; }

static const char *fmt_name(int c) { return c == CM_MP4 ? "mp4" : c == CM_MOV ? "mov" : "matroska"; }
static void copy_tag(char *d, size_t n, AVDictionary *m, const char *k) { AVDictionaryEntry *e = av_dict_get(m, k, 0, 0); av_strlcpy(d, e ? e->value : "", n); }
static int fits(int container, enum AVCodecID id) { return avformat_query_codec(av_guess_format(fmt_name(container), 0, 0), id, FF_COMPLIANCE_EXPERIMENTAL) == 1; }

/* Some films name their HDR colors only in the picture data, not in the file's header. Decode one picture to find out; the copy then says so in its own header. */
/* The original comes as an open file. Reading by position keeps each opening apart. */
typedef struct { int fd; cm_io io; int64_t at, size; } from;
static int frd(void *o, uint8_t *b, int n) { from *f = o; if (f->io.read && f->io.seek(f->io.ctx, f->at, SEEK_SET) < 0) return AVERROR(EIO); errno = EIO; ssize_t r = f->io.read ? f->io.read(f->io.ctx, b, n) : pread(f->fd, b, n, f->at); if (r > 0) f->at += r; return r == 0 ? AVERROR_EOF : r < 0 ? AVERROR(errno) : (int)r; }
static int64_t fsk(void *o, int64_t p, int w) { from *f = o; w &= ~AVSEEK_FORCE; if (w == AVSEEK_SIZE) return f->size; int64_t t = w == SEEK_SET ? p : w == SEEK_CUR ? f->at + p : f->size + p; if (t < 0) return AVERROR(EINVAL); return f->at = t; }
static void src_close(AVFormatContext **ic) { if (!*ic) return; AVIOContext *pb = (*ic)->pb; avformat_close_input(ic); if (pb) { av_free(pb->opaque); av_freep(&pb->buffer); avio_context_free(&pb); } }
static int src_open(cm_src s, AVFormatContext **ic, AVDictionary **o) {
  struct stat st; int64_t size; if (s.io.read) { if ((size = s.io.seek(s.io.ctx, 0, AVSEEK_SIZE)) < 0) return AVERROR(EIO); } else { if (fstat(s.fd, &st)) return AVERROR(errno); size = st.st_size; }
  from *f = av_mallocz(sizeof *f); f->fd = s.fd; f->io = s.io; f->size = size;
  AVIOContext *pb = avio_alloc_context(av_malloc(1 << 18), 1 << 18, 0, f, frd, 0, fsk); *ic = avformat_alloc_context(); (*ic)->pb = pb; (*ic)->flags |= AVFMT_FLAG_CUSTOM_IO;
  int r = avformat_open_input(ic, s.name, 0, o); if (r < 0) { av_free(f); av_freep(&pb->buffer); avio_context_free(&pb); } return r;
}
static void color_from_picture(cm_src src, int stream, AVCodecParameters *c) {
  const AVPixFmtDescriptor *d = av_pix_fmt_desc_get(c->format); if (c->codec_type != AVMEDIA_TYPE_VIDEO || c->color_trc != AVCOL_TRC_UNSPECIFIED || !d || d->comp[0].depth < 10) return;
  const AVCodec *k = avcodec_find_decoder(c->codec_id); AVFormatContext *ic = 0; AVCodecContext *dc = 0; AVPacket *p = av_packet_alloc(); AVFrame *f = av_frame_alloc(); AVDictionary *o = 0; av_dict_set(&o, "protocol_whitelist", "none", 0);
  if (k && p && f && src_open(src, &ic, &o) >= 0 && stream < (int)ic->nb_streams && (dc = avcodec_alloc_context3(k)) && avcodec_parameters_to_context(dc, c) >= 0 && avcodec_open2(dc, k, 0) >= 0)
    for (int n = 0, got = 0; n < 120 && !got && av_read_frame(ic, p) >= 0; av_packet_unref(p)) {
      if (p->stream_index != stream) continue;
      n++; avcodec_send_packet(dc, p);
      if (avcodec_receive_frame(dc, f) >= 0) { got = 1; c->color_trc = f->color_trc; if (f->color_primaries != AVCOL_PRI_UNSPECIFIED) c->color_primaries = f->color_primaries; if (f->colorspace != AVCOL_SPC_UNSPECIFIED) c->color_space = f->colorspace; }
    }
  av_dict_free(&o); av_packet_free(&p); av_frame_free(&f); avcodec_free_context(&dc); src_close(&ic);
}

/* Real containers only. A playlist renamed to .mkv would otherwise pull in other files. */
#define FORMATS "matroska,webm,mov,mp4,m4a,3gp,3g2,mj2,avi,asf,asf_o,mpegts,mpeg,mpegvideo,m4v,flv,live_flv,ogg,mxf,rm,dv,wtv,nut,yuv4mpegpipe"
static int open_source(cm_src src, AVFormatContext **ic) {
  int r; AVDictionary *o = 0; av_dict_set(&o, "fflags", "+genpts", 0); av_dict_set(&o, "protocol_whitelist", "none", 0);   /* a playlist file must not fetch anything */
  av_dict_set(&o, "format_whitelist", FORMATS, 0);
  r = src_open(src, ic, &o); av_dict_free(&o); if (r < 0) return r;
  if ((r = avformat_find_stream_info(*ic, 0)) < 0) return r;
  for (unsigned i = 0; i < (*ic)->nb_streams; i++) color_from_picture(src, i, (*ic)->streams[i]->codecpar);
  return r;
}

int cm_probe(cm_src src, cm_info *info) {
  cm_info_free(info); memset(info, 0, sizeof *info); AVFormatContext *ic = 0; int r = 0, videos = 0;
  CK(open_source(src, &ic));
  info->tracks = av_calloc(ic->nb_streams + 1, sizeof(cm_track));
  int ok[3] = {1, 1, 1};
  for (unsigned i = 0; i < ic->nb_streams; i++) {
    AVStream *s = ic->streams[i]; AVCodecParameters *c = s->codecpar; cm_track *t = &info->tracks[info->ntracks];
    if (s->disposition & AV_DISPOSITION_ATTACHED_PIC) continue;   /* cover art */
    switch (c->codec_type) {
      case AVMEDIA_TYPE_VIDEO: t->kind = CM_VIDEO; break; case AVMEDIA_TYPE_AUDIO: t->kind = CM_AUDIO; break;
      case AVMEDIA_TYPE_SUBTITLE: t->kind = CM_SUBTITLE; break; case AVMEDIA_TYPE_ATTACHMENT: t->kind = CM_FONT; break; default: continue; }
    t->source = i; av_strlcpy(t->codec, avcodec_get_name(c->codec_id), sizeof t->codec);
    const char *p = avcodec_profile_name(c->codec_id, c->profile); av_strlcpy(t->profile, p ? p : "", sizeof t->profile);
    copy_tag(t->language, sizeof t->language, s->metadata, "language"); copy_tag(t->title, sizeof t->title, s->metadata, t->kind == CM_FONT ? "filename" : "title");
    t->width = c->width; t->height = c->height; t->channels = c->ch_layout.nb_channels; t->sample_rate = c->sample_rate;
    t->is_default = !!(s->disposition & AV_DISPOSITION_DEFAULT); t->is_forced = !!(s->disposition & AV_DISPOSITION_FORCED);
    if (t->kind == CM_VIDEO) {
      const AVPixFmtDescriptor *d = av_pix_fmt_desc_get(c->format); t->bit_depth = d ? d->comp[0].depth : 0;
      t->hdr = c->color_trc == AVCOL_TRC_SMPTE2084 ? 1 : c->color_trc == AVCOL_TRC_ARIB_STD_B67 ? 2 : 0;
      AVRational f = s->avg_frame_rate.num ? s->avg_frame_rate : s->r_frame_rate; t->fps = f.den ? av_q2d(f) : 0;
      const AVPacketSideData *sd = av_packet_side_data_get(c->coded_side_data, c->nb_coded_side_data, AV_PKT_DATA_DOVI_CONF);
      if (sd) t->dolby_vision = ((AVDOVIDecoderConfigurationRecord *)sd->data)->dv_profile;
      videos++;
    } else if (t->kind == CM_AUDIO) t->bit_depth = c->bits_per_raw_sample ? c->bits_per_raw_sample : c->bits_per_coded_sample;
    if (t->kind <= CM_AUDIO) {
      t->place = CM_MAIN;
      if (c->codec_id == AV_CODEC_ID_NONE) { r = AVERROR_DECODER_NOT_FOUND; goto end; }   /* damaged or DRM-protected */
      for (int k = 0; k < 3; k++) if (!fits(k, c->codec_id)) ok[k] = 0;
    } else {
      t->place = (t->kind == CM_FONT || c->codec_id == AV_CODEC_ID_MOV_TEXT || fits(CM_MKV, c->codec_id)) ? CM_COMPANION : CM_NOT_STORED;
      if (t->place == CM_COMPANION) info->has_companion = 1;
    }
    info->ntracks++;
  }
  if (!videos) { r = AVERROR_STREAM_NOT_FOUND; goto end; }
  info->container = ok[CM_MP4] ? CM_MP4 : ok[CM_MOV] ? CM_MOV : CM_MKV;
  info->duration = ic->duration > 0 ? ic->duration / (double)AV_TIME_BASE : 0;
  info->chapters = av_calloc(ic->nb_chapters + 1, sizeof(cm_chapter));
  for (unsigned i = 0; i < ic->nb_chapters; i++) { AVChapter *c = ic->chapters[i]; cm_chapter *o = &info->chapters[info->nchapters++];
    o->start = c->start * av_q2d(c->time_base); o->end = c->end * av_q2d(c->time_base); copy_tag(o->title, sizeof o->title, c->metadata, "title"); }
  r = 0;
end:
  src_close(&ic); if (r < 0) cm_info_free(info); return r;
}

/* ---- Hashing. Containers frame the same coded data differently, so only the data itself is hashed. ---- */
typedef struct { CC_SHA256_CTX h; enum AVCodecID id; int nal; /* 0 none, -1 start codes, else length size */ int adts; } hasher;
static void hash_init(hasher *h, AVCodecParameters *c) {
  memset(h, 0, sizeof *h); CC_SHA256_Init(&h->h); h->id = c->codec_id;
  if (c->codec_id == AV_CODEC_ID_H264) h->nal = c->extradata_size >= 7 && c->extradata[0] == 1 ? (c->extradata[4] & 3) + 1 : -1;
  if (c->codec_id == AV_CODEC_ID_HEVC) h->nal = c->extradata_size >= 23 && (c->extradata[0] || c->extradata[1] || c->extradata[2] > 1) ? (c->extradata[21] & 3) + 1 : -1;
  h->adts = c->codec_id == AV_CODEC_ID_AAC && c->extradata_size == 0;
}
static void nal(hasher *h, const uint8_t *p, int64_t n) {   /* picture data only: parameter sets may move to the header */
  while (n > 0 && !p[n-1]) n--; if (n < 1) return;
  int t = h->id == AV_CODEC_ID_H264 ? p[0] & 31 : (p[0] >> 1) & 63;
  if (h->id == AV_CODEC_ID_H264 ? (t >= 1 && t <= 5) : t < 32) CC_SHA256_Update(&h->h, p, (CC_LONG)n);
}
static void hash_packet(hasher *h, const uint8_t *p, int n) {
  if (h->nal > 0) { int64_t o = 0; while (o + h->nal <= n) { int64_t l = 0; for (int i = 0; i < h->nal; i++) l = l << 8 | p[o + i]; o += h->nal; if (l > n - o) l = n - o; nal(h, p + o, l); o += l; } return; }
  if (h->nal < 0) { int64_t s = -1; for (int64_t i = 0; i + 2 < n; i++) if (!p[i] && !p[i+1] && p[i+2] == 1) { if (s >= 0) nal(h, p + s, i - s); s = i + 3; i += 2; } if (s >= 0) nal(h, p + s, n - s); return; }
  if (h->adts && n > 7 && p[0] == 0xff && (p[1] & 0xf0) == 0xf0) { int k = p[1] & 1 ? 7 : 9; p += k; n -= k; }
  if (h->id == AV_CODEC_ID_AV1 && n >= 2 && p[0] == 0x12 && !p[1]) { p += 2; n -= 2; }
  if (n > 0) CC_SHA256_Update(&h->h, p, (CC_LONG)n);
}

/* ---- Times. MKV stores whole milliseconds and no decode times. TrueHD frames are 0.83 ms, so their times collide.
   Audio times are rebuilt from sample counts, and video decode times from the sorted display times. ---- */
typedef struct { int64_t next, last, heap[64], first, dur; int n, delay, src_dts; int64_t seen; } fix;
static int frame_samples(AVCodecParameters *c, AVPacket *p) {   /* some formats do not declare their frame length, so decode one */
  const AVCodec *k = avcodec_find_decoder(c->codec_id); if (!k) return 0;
  AVCodecContext *d = avcodec_alloc_context3(k); AVFrame *f = av_frame_alloc(); int n = 0;
  if (avcodec_parameters_to_context(d, c) >= 0 && avcodec_open2(d, 0, 0) >= 0 && avcodec_send_packet(d, p) >= 0 && avcodec_receive_frame(d, f) >= 0) n = f->nb_samples;
  av_frame_free(&f); avcodec_free_context(&d); return n;
}
static void fix_audio(fix *x, AVPacket *p, AVCodecParameters *c, AVRational itb, AVRational otb) {
  int64_t ts = p->pts != AV_NOPTS_VALUE ? p->pts : p->dts; if (ts != AV_NOPTS_VALUE) ts = av_rescale_q(ts, itb, otb);
  /* A guess from the bit rate is wrong for Dolby Digital Plus, whose frames say how long they are. */
  int d = c->codec_id == AV_CODEC_ID_AC3 ? 1536 : c->codec_id == AV_CODEC_ID_EAC3 && p->size > 5 && p->data[0] == 0x0B && p->data[1] == 0x77 ? (p->data[4] >> 6 == 3 ? 6 : (int[]){1, 2, 3, 6}[p->data[4] >> 4 & 3]) * 256 : av_get_audio_frame_duration2(c, p->size); if (d <= 0) d = c->frame_size; if (d <= 0) d = c->frame_size = frame_samples(c, p);
  if (d <= 0) d = (int)av_rescale_q(p->duration, itb, otb); if (d <= 0) d = 1;
  if (!x->seen) { x->next = ts != AV_NOPTS_VALUE ? ts : 0; x->last = INT64_MIN; }
  if (ts != AV_NOPTS_VALUE && llabs(ts - x->next) > c->sample_rate / 50) x->next = ts;   /* a real gap, or a wrong frame length */
  if (x->next <= x->last) x->next = x->last + 1;
  x->seen++; p->pts = p->dts = x->last = x->next; p->duration = d; x->next += d;
}
static int fix_video(fix *x, AVPacket *p) {
  if (p->pts == AV_NOPTS_VALUE) p->pts = p->dts; if (p->pts == AV_NOPTS_VALUE) return CM_REORDER;
  if (!x->seen) { x->first = p->pts; x->last = INT64_MIN; }
  int64_t dts;
  if (x->src_dts && p->dts != AV_NOPTS_VALUE) dts = p->dts;
  else {
    if (x->n >= 63) return CM_REORDER;
    int i = x->n++; while (i > 0 && x->heap[i-1] > p->pts) { x->heap[i] = x->heap[i-1]; i--; } x->heap[i] = p->pts;
    if (x->seen < x->delay) dts = x->first - (x->delay - x->seen) * x->dur;
    else { dts = x->heap[0]; memmove(x->heap, x->heap + 1, --x->n * sizeof(int64_t)); }
  }
  x->seen++; if (x->last != INT64_MIN && dts <= x->last) dts = x->last + 1; if (dts > p->pts) return CM_REORDER; x->last = p->dts = dts; return 0;
}

/* The app seals what it's given a megabyte at a time and can't go back to it, except in the first one. FFmpeg goes back into the
   index at the end of a file to fill in sizes, so the end is kept here until it's complete. */
typedef struct { cm_io *io; int holding; uint8_t *b; int64_t from, at, n, cap; } sink;
static int swr(void *o, const uint8_t *b, int n) {
  sink *s = o; if (!s->holding || s->at < s->from) { if (s->holding && s->at + n > s->from) return AVERROR(EIO); int r = wr(s->io, b, n); if (r >= 0) s->at += n; return r; }
  int64_t o0 = s->at - s->from, e = o0 + n; if (o0 > s->n) return AVERROR(EIO);
  if (e > s->cap) { int64_t c = FFMAX(e, s->cap * 2); uint8_t *x = av_realloc(s->b, c); if (!x) return AVERROR(ENOMEM); s->b = x; s->cap = c; }
  memcpy(s->b + o0, b, n); s->n = FFMAX(s->n, e); s->at += n; return n;
}
static int64_t ssk(void *o, int64_t p, int w) {
  sink *s = o; w &= ~AVSEEK_FORCE; if (!s->holding) { int64_t r = sk(s->io, p, w); if (w != AVSEEK_SIZE && r >= 0) s->at = r; return r; }
  if (w == AVSEEK_SIZE) return s->from + s->n;
  int64_t t = w == SEEK_SET ? p : w == SEEK_CUR ? s->at + p : s->from + s->n + p; if (t < 0) return AVERROR(EINVAL);
  if (t < s->from) { int64_t r = sk(s->io, t, SEEK_SET); if (r < 0) return r; } return s->at = t;
}
/* Writes the trailer: everything before it goes out first, and it follows in one go once it's finished. */
static int finish_out(AVFormatContext *oc) {
  int r = av_interleaved_write_frame(oc, 0); if (r < 0) return r; avio_flush(oc->pb); if (oc->pb->error) return oc->pb->error;
  sink *s = oc->pb->opaque; s->from = s->at; s->holding = 1; if ((r = av_write_trailer(oc)) < 0) return r; avio_flush(oc->pb); if (oc->pb->error) return oc->pb->error;
  int64_t q = sk(s->io, s->from, SEEK_SET); if (q < 0) return (int)q;
  for (int64_t i = 0; i < s->n;) { int k = (int)FFMIN(s->n - i, 1 << 20); if ((r = wr(s->io, s->b + i, k)) < 0) return r; i += k; }
  return 0;
}
static int open_out(AVFormatContext **oc, int container, cm_io *io) {
  int r = avformat_alloc_output_context2(oc, 0, fmt_name(container), 0); if (r < 0) return r;
  (*oc)->strict_std_compliance = FF_COMPLIANCE_EXPERIMENTAL; sink *z = av_mallocz(sizeof *z); if (!z) return AVERROR(ENOMEM); z->io = io;
  (*oc)->pb = avio_alloc_context(av_malloc(1 << 20), 1 << 20, 1, z, 0, swr, ssk); (*oc)->flags |= AVFMT_FLAG_CUSTOM_IO; return 0;
}
static void close_out(AVFormatContext *oc) { if (!oc) return; if (oc->pb) { sink *s = oc->pb->opaque; av_free(s->b); av_free(s); av_freep(&oc->pb->buffer); avio_context_free(&oc->pb); } avformat_free_context(oc); }

int cm_import(cm_src src, cm_io out, cm_io comp, int extra_delay, cm_info *info) {
  int r = 0, *map = 0, cap = 4096; AVFormatContext *ic = 0, *oc = 0, *cc = 0; AVPacket *p = av_packet_alloc(); fix *fx = 0; hasher *hs = 0; cm_track **tr = 0;
  CK(open_source(src, &ic)); int ns = ic->nb_streams;
  map = av_malloc_array(ns, sizeof(int)); fx = av_calloc(ns, sizeof(fix)); hs = av_calloc(ns, sizeof(hasher)); tr = av_calloc(ns, sizeof(cm_track *));
  av_freep(&info->keyframes); info->nkeyframes = 0; info->keyframes = av_malloc_array(cap, sizeof(double)); double end = 0; int keyed = -1;
  CK(open_out(&oc, info->container, &out)); if (info->has_companion) CK(open_out(&cc, CM_MKV, &comp));
  int src_dts = !strstr(ic->iformat->name, "matroska");
  for (int i = 0; i < ns; i++) { map[i] = -1; ic->streams[i]->discard = AVDISCARD_ALL; }
  for (int k = 0; k < info->ntracks; k++) {
    cm_track *t = &info->tracks[k]; if (t->place == CM_NOT_STORED) continue; if (t->source >= ns) { r = AVERROR_INVALIDDATA; goto end; }
    int i = t->source; AVStream *z = ic->streams[i]; AVCodecParameters *c = z->codecpar; z->discard = AVDISCARD_DEFAULT; tr[i] = t; t->packets = 0;
    AVStream *s = avformat_new_stream(t->place == CM_MAIN ? oc : cc, 0); map[i] = s->index; CK(avcodec_parameters_copy(s->codecpar, c)); hash_init(&hs[i], c);
    s->codecpar->codec_tag = c->codec_id == AV_CODEC_ID_HEVC && info->container != CM_MKV ? MKTAG('h','v','c','1') : 0;
    if (c->codec_id == AV_CODEC_ID_MOV_TEXT) { s->codecpar->codec_id = AV_CODEC_ID_SUBRIP; av_freep(&s->codecpar->extradata); s->codecpar->extradata_size = 0; hs[i].id = AV_CODEC_ID_SUBRIP; }
    s->disposition = z->disposition; s->sample_aspect_ratio = z->sample_aspect_ratio; av_dict_copy(&s->metadata, z->metadata, 0);
    if (t->kind == CM_FONT) { if (!av_dict_get(s->metadata, "filename", 0, 0)) av_dict_set(&s->metadata, "filename", "attachment", 0); if (!av_dict_get(s->metadata, "mimetype", 0, 0)) av_dict_set(&s->metadata, "mimetype", "application/octet-stream", 0);
      CC_SHA256_Update(&hs[i].h, c->extradata, c->extradata_size); }
    s->time_base = t->kind == CM_AUDIO ? (AVRational){1, c->sample_rate} : z->time_base; s->avg_frame_rate = z->avg_frame_rate;
    if (t->kind == CM_AUDIO && !s->codecpar->frame_size) s->codecpar->frame_size = av_get_audio_frame_duration2(c, 0);
    AVRational f = z->avg_frame_rate.num ? z->avg_frame_rate : z->r_frame_rate.num ? z->r_frame_rate : (AVRational){24, 1};
    fx[i].delay = c->video_delay + extra_delay; fx[i].dur = FFMAX(1, av_rescale_q(1, av_inv_q(f), z->time_base)); fx[i].src_dts = src_dts && !extra_delay;
    if (t->kind == CM_VIDEO && keyed < 0) keyed = i;
  }
  CK(avformat_write_header(oc, 0)); if (cc) CK(avformat_write_header(cc, 0));
  int64_t start = ic->start_time != AV_NOPTS_VALUE && ic->start_time > 0 ? ic->start_time : 0;   /* recordings often start hours in */
  while ((r = av_read_frame(ic, p)) >= 0) {
    int i = p->stream_index; if (i >= ns || map[i] < 0) { av_packet_unref(p); continue; }
    AVStream *z = ic->streams[i]; cm_track *t = tr[i]; AVStream *o = (t->place == CM_MAIN ? oc : cc)->streams[map[i]];
    int64_t s0 = av_rescale_q(start, AV_TIME_BASE_Q, z->time_base); if (p->pts != AV_NOPTS_VALUE) p->pts -= s0; if (p->dts != AV_NOPTS_VALUE) p->dts -= s0;
    if (z->codecpar->codec_id == AV_CODEC_ID_MOV_TEXT) { int n = p->size >= 2 ? p->data[0] << 8 | p->data[1] : 0; if (!n || n > p->size - 2) { av_packet_unref(p); continue; } p->data += 2; p->size = n; }
    hash_packet(&hs[i], p->data, p->size); t->packets++;
    if (t->kind == CM_AUDIO) { AVRational q = {1, z->codecpar->sample_rate}; fix_audio(&fx[i], p, z->codecpar, z->time_base, q); av_packet_rescale_ts(p, q, o->time_base); }
    else if (t->kind == CM_VIDEO) {
      CK(fix_video(&fx[i], p)); double at = p->pts * av_q2d(z->time_base);
      if (i == keyed) { if (p->flags & AV_PKT_FLAG_KEY) { if (info->nkeyframes == cap) { cap *= 2; info->keyframes = av_realloc_array(info->keyframes, cap, sizeof(double)); if (!info->keyframes) { r = AVERROR(ENOMEM); goto end; } } info->keyframes[info->nkeyframes++] = at; }
        at += fx[i].dur * av_q2d(z->time_base); if (at > end) end = at; }
      av_packet_rescale_ts(p, z->time_base, o->time_base);
    } else {
      if (p->pts == AV_NOPTS_VALUE) p->pts = p->dts; p->dts = p->pts; if (fx[i].seen++ && p->pts < fx[i].last) p->pts = p->dts = fx[i].last; fx[i].last = p->pts;
      av_packet_rescale_ts(p, z->time_base, o->time_base); p->stream_index = map[i]; p->pos = -1; CK(av_write_frame(cc, p)); av_packet_unref(p); continue;
    }
    p->stream_index = map[i]; p->pos = -1; CK(av_interleaved_write_frame(oc, p));
  }
  if (r != AVERROR_EOF) goto end;
  if (ic->pb && ic->pb->error) { r = ic->pb->error; goto end; }   /* a drive that vanished also ends the file */
  CK(finish_out(oc)); if (cc) CK(finish_out(cc));
  if (end > 0) info->duration = end;
  for (int i = 0; i < ns; i++) if (tr[i]) CC_SHA256_Final(tr[i]->hash, &hs[i].h);
  r = 0;
end:
  close_out(oc); close_out(cc); src_close(&ic); av_packet_free(&p); av_free(map); av_free(fx); av_free(hs); av_free(tr); return r;
}

int cm_verify(cm_io in, int place, const cm_info *info) {
  int r = 0; hasher *hs = 0; int64_t *count = 0; AVPacket *p = av_packet_alloc(); AVFormatContext *ic = avformat_alloc_context(); AVIOContext *pb = 0;
  pb = ic->pb = avio_alloc_context(av_malloc(1 << 20), 1 << 20, 0, &in, rd, 0, sk); ic->flags |= AVFMT_FLAG_CUSTOM_IO;
  ic->flags |= AVFMT_FLAG_NOPARSE | AVFMT_FLAG_NOFILLIN;
  AVDictionary *o = 0; if (place == CM_MAIN && info->container != CM_MKV) av_dict_set(&o, "ignore_editlist", "1", 0);   /* every packet, even ones the player skips */
  r = avformat_open_input(&ic, 0, 0, &o); av_dict_free(&o); if (r < 0) goto end;
  hs = av_calloc(ic->nb_streams + 1, sizeof(hasher)); count = av_calloc(ic->nb_streams + 1, 8);
  for (unsigned i = 0; i < ic->nb_streams; i++) { hash_init(&hs[i], ic->streams[i]->codecpar); if (ic->streams[i]->codecpar->codec_type == AVMEDIA_TYPE_ATTACHMENT) CC_SHA256_Update(&hs[i].h, ic->streams[i]->codecpar->extradata, ic->streams[i]->codecpar->extradata_size); }
  while ((r = av_read_frame(ic, p)) >= 0) { if (p->stream_index < (int)ic->nb_streams) { hash_packet(&hs[p->stream_index], p->data, p->size); count[p->stream_index]++; } av_packet_unref(p); }
  if (r != AVERROR_EOF) goto end; CK(pb->error);
  r = 0; unsigned n = 0; uint8_t h[32];
  for (int k = 0; k < info->ntracks; k++) { if (info->tracks[k].place != place) continue;
    if (n >= ic->nb_streams) { r = CM_MISMATCH; goto end; } CC_SHA256_Final(h, &hs[n].h); if (memcmp(h, info->tracks[k].hash, 32)) { r = CM_MISMATCH; goto end; } n++; }
end:
  avformat_close_input(&ic); if (pb) { av_freep(&pb->buffer); avio_context_free(&pb); } av_packet_free(&p); av_free(hs); av_free(count); return r;
}
