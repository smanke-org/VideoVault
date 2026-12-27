#include "CMedia.h"
#include <libavcodec/avcodec.h>
#include <libavfilter/avfilter.h>
#include <libavfilter/buffersink.h>
#include <libavfilter/buffersrc.h>
#include <libavformat/avformat.h>
#include <libavutil/display.h>
#include <libavutil/hwcontext.h>
#include <libavutil/pixdesc.h>
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>
#include <VideoToolbox/VideoToolbox.h>
#include <math.h>
#define CK(x) do { r = (x); if (r < 0) goto end; } while (0)

struct cm_dec {
  cm_io io; AVFormatContext *ic; AVCodecContext *dc; int s, kind, eof, soft; AVPacket *p; AVFrame *f;
  struct SwsContext *sws; int sw, sh, sf; CVPixelBufferPoolRef pool; int pw, ph; OSType pf;
  AVFilterGraph *fg; AVFilterContext *src, *snk; int fdone, fw, fh, ff;
  SwrContext *swr; int srate, schan, sfmt; uint64_t slay; double last;
  AVSubtitle sub; int have, rect; double sub_at;
};
static int rd(void *o, uint8_t *b, int n) { cm_io *i = o; int r = i->read(i->ctx, b, n); return r == 0 ? AVERROR_EOF : r < 0 ? AVERROR(EIO) : r; }
static int64_t sk(void *o, int64_t p, int w) { cm_io *i = o; return i->seek(i->ctx, p, w & ~AVSEEK_FORCE); }
static enum AVPixelFormat pick(AVCodecContext *c, const enum AVPixelFormat *f) {
  for (const enum AVPixelFormat *x = f; *x != AV_PIX_FMT_NONE; x++) if (*x == AV_PIX_FMT_VIDEOTOOLBOX) return *x;
  for (; *f != AV_PIX_FMT_NONE; f++) if (!(av_pix_fmt_desc_get(*f)->flags & AV_PIX_FMT_FLAG_HWACCEL)) return *f;
  return AV_PIX_FMT_NONE;
}
static int interlaced(AVCodecParameters *c) { return c->field_order != AV_FIELD_UNKNOWN && c->field_order != AV_FIELD_PROGRESSIVE; }

static int open_codec(cm_dec *d) {
  int r; AVStream *st = d->ic->streams[d->s]; AVCodecParameters *c = st->codecpar; const AVCodec *k = 0; AVBufferRef *dev = 0;
  int hw = d->kind == CM_VIDEO && !d->soft && !interlaced(c);   /* interlaced pictures need the software filter */
  if (hw && c->codec_id == AV_CODEC_ID_AV1 && VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)) k = avcodec_find_decoder_by_name("av1");
  if (!k) k = avcodec_find_decoder(c->codec_id);
  if (!k) return AVERROR_DECODER_NOT_FOUND;
  if (!(d->dc = avcodec_alloc_context3(k))) return AVERROR(ENOMEM);
  CK(avcodec_parameters_to_context(d->dc, c)); d->dc->pkt_timebase = st->time_base;
  if (d->kind == CM_VIDEO) {
    d->dc->thread_count = 0;
    if (hw && av_hwdevice_ctx_create(&dev, AV_HWDEVICE_TYPE_VIDEOTOOLBOX, 0, 0, 0) >= 0) { d->dc->hw_device_ctx = dev; d->dc->get_format = pick; }
  }
  r = avcodec_open2(d->dc, k, 0);
end: return r;
}
int cm_dec_open(cm_io io, int kind, int n, cm_dec **out) {
  cm_dec *d = av_mallocz(sizeof *d); int r; enum AVMediaType t = kind == CM_VIDEO ? AVMEDIA_TYPE_VIDEO : kind == CM_AUDIO ? AVMEDIA_TYPE_AUDIO : AVMEDIA_TYPE_SUBTITLE;
  *out = 0; if (!d) return AVERROR(ENOMEM);
  d->io = io; d->kind = kind; d->s = -1; d->last = -1; d->p = av_packet_alloc(); d->f = av_frame_alloc(); d->ic = avformat_alloc_context();
  d->ic->pb = avio_alloc_context(av_malloc(1 << 16), 1 << 16, 0, &d->io, rd, 0, sk); d->ic->flags |= AVFMT_FLAG_CUSTOM_IO; AVIOContext *pb = d->ic->pb;
  r = avformat_open_input(&d->ic, 0, 0, 0); if (r < 0) { av_freep(&pb->buffer); avio_context_free(&pb); goto end; }
  for (unsigned i = 0; i < d->ic->nb_streams; i++) { AVStream *st = d->ic->streams[i]; if (d->s < 0 && st->codecpar->codec_type == t && !(st->disposition & AV_DISPOSITION_ATTACHED_PIC) && n-- == 0) d->s = i; else st->discard = AVDISCARD_ALL; }
  if (d->s < 0) { r = AVERROR_STREAM_NOT_FOUND; goto end; }
  CK(open_codec(d)); *out = d; return 0;
end: cm_dec_close(d); return r;
}
void cm_dec_close(cm_dec *d) {
  if (!d) return;
  if (d->have) avsubtitle_free(&d->sub);
  avcodec_free_context(&d->dc); avfilter_graph_free(&d->fg); sws_freeContext(d->sws); swr_free(&d->swr); if (d->pool) CVPixelBufferPoolRelease(d->pool);
  if (d->ic) { AVIOContext *pb = d->ic->pb; avformat_close_input(&d->ic); if (pb) { av_freep(&pb->buffer); avio_context_free(&pb); } }
  av_packet_free(&d->p); av_frame_free(&d->f); av_free(d);
}
int cm_dec_seek(cm_dec *d, double t) {
  AVStream *st = d->ic->streams[d->s]; int64_t a = llrint(FFMAX(0, t) / av_q2d(st->time_base));
  int r = avformat_seek_file(d->ic, d->s, INT64_MIN, a, a, 0); if (r < 0) r = avformat_seek_file(d->ic, d->s, INT64_MIN, a, INT64_MAX, 0);
  if (d->have) { avsubtitle_free(&d->sub); d->have = 0; }
  avcodec_flush_buffers(d->dc); avfilter_graph_free(&d->fg); d->fdone = 0; swr_free(&d->swr); d->eof = 0; d->last = -1; return r < 0 ? r : 0;
}
int cm_dec_rotation(cm_dec *d) {
  AVCodecParameters *c = d->ic->streams[d->s]->codecpar; const AVPacketSideData *s = av_packet_side_data_get(c->coded_side_data, c->nb_coded_side_data, AV_PKT_DATA_DISPLAYMATRIX);
  if (!s || s->size < 36) return 0; double a = -av_display_rotation_get((const int32_t *)s->data); return isnan(a) ? 0 : (((int)lround(a / 90) * 90) % 360 + 360) % 360;
}

double cm_dec_aspect(cm_dec *d) {
  AVStream *s = d->ic->streams[d->s]; AVRational a = av_guess_sample_aspect_ratio(d->ic, s, 0); double w = s->codecpar->width, h = s->codecpar->height;
  return w > 0 && h > 0 ? w / h * (a.num > 0 && a.den > 0 ? av_q2d(a) : 1) : 16.0 / 9;
}

/* One decoded frame into d->f */
static int next(cm_dec *d) {
  int bad = 0;
  for (;;) {
    int r = avcodec_receive_frame(d->dc, d->f);
    if (r >= 0) return 0;
    if (r == AVERROR_EOF) return 1;
    if (r != AVERROR(EAGAIN)) { if (r == AVERROR(ENOMEM) || ++bad > 200) return r; if (d->eof) return 1; }
    if (d->eof) return 1;
    r = av_read_frame(d->ic, d->p);
    if (r == AVERROR_EOF) { d->eof = 1; avcodec_send_packet(d->dc, 0); continue; }
    if (r < 0) return r;
    if (d->p->stream_index == d->s) {
      r = avcodec_send_packet(d->dc, d->p);
      if (r < 0 && r != AVERROR(EAGAIN) && ++bad > 200) { av_packet_unref(d->p); return r; }   /* a damaged spot is skipped, a hopeless track is not */
    }
    av_packet_unref(d->p);
  }
}

static void tag(CVPixelBufferRef b, CFStringRef k, CFTypeRef v) { if (v) CVBufferSetAttachment(b, k, v, kCVAttachmentMode_ShouldPropagate); }
static void describe(cm_dec *d, CVPixelBufferRef b, AVFrame *f, int rgb) {
  int sd = f->height <= 576, pal = f->height == 576; enum AVColorPrimaries p = f->color_primaries; enum AVColorTransferCharacteristic t = f->color_trc; enum AVColorSpace m = rgb ? AVCOL_SPC_BT709 : f->colorspace;
  if (p == AVCOL_PRI_UNSPECIFIED || p == AVCOL_PRI_RESERVED0) p = m == AVCOL_SPC_BT2020_NCL ? AVCOL_PRI_BT2020 : sd ? (pal ? AVCOL_PRI_BT470BG : AVCOL_PRI_SMPTE170M) : AVCOL_PRI_BT709;
  if (t == AVCOL_TRC_UNSPECIFIED || t == AVCOL_TRC_RESERVED0) t = AVCOL_TRC_BT709;
  if (m == AVCOL_SPC_UNSPECIFIED || m == AVCOL_SPC_RESERVED) m = sd ? AVCOL_SPC_SMPTE170M : AVCOL_SPC_BT709;
  CFStringRef cp = CVColorPrimariesGetStringForIntegerCodePoint(p), ct = CVTransferFunctionGetStringForIntegerCodePoint(t), cm = CVYCbCrMatrixGetStringForIntegerCodePoint(m);
  tag(b, kCVImageBufferColorPrimariesKey, cp); tag(b, kCVImageBufferTransferFunctionKey, ct); tag(b, kCVImageBufferYCbCrMatrixKey, cm);
  AVRational a = av_guess_sample_aspect_ratio(d->ic, d->ic->streams[d->s], f);
  if (a.num > 0 && a.den > 0 && a.num != a.den) {
    CFNumberRef h = CFNumberCreate(0, kCFNumberIntType, &a.num), v = CFNumberCreate(0, kCFNumberIntType, &a.den); const void *k[] = {kCVImageBufferPixelAspectRatioHorizontalSpacingKey, kCVImageBufferPixelAspectRatioVerticalSpacingKey}, *x[] = {h, v};
    CFDictionaryRef q = CFDictionaryCreate(0, k, x, 2, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks); tag(b, kCVImageBufferPixelAspectRatioKey, q); CFRelease(q); CFRelease(h); CFRelease(v);
  }
}
/* Software pictures are copied into the layout the screen and the video hardware take */
static int convert(cm_dec *d, AVFrame *f, CVPixelBufferRef *out) {
  const AVPixFmtDescriptor *q = av_pix_fmt_desc_get(f->format); int deep = q->comp[0].depth > 8, rgb = q->flags & AV_PIX_FMT_FLAG_RGB, r = 0, j = f->format == AV_PIX_FMT_YUVJ420P || f->format == AV_PIX_FMT_YUVJ422P || f->format == AV_PIX_FMT_YUVJ444P;
  int full = !rgb && !j && f->color_range == AVCOL_RANGE_JPEG;
  OSType pf = deep ? (full ? kCVPixelFormatType_420YpCbCr10BiPlanarFullRange : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange) : full ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
  int w = f->width & ~1, h = f->height & ~1; if (w < 2 || h < 2) return AVERROR_INVALIDDATA;
  if (!d->pool || d->pw != w || d->ph != h || d->pf != pf) {
    if (d->pool) { CVPixelBufferPoolRelease(d->pool); d->pool = 0; }
    CFNumberRef n[3]; int v[3] = {(int)pf, w, h}; for (int i = 0; i < 3; i++) n[i] = CFNumberCreate(0, kCFNumberIntType, v + i);
    CFDictionaryRef io = CFDictionaryCreate(0, 0, 0, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks); const void *k[] = {kCVPixelBufferPixelFormatTypeKey, kCVPixelBufferWidthKey, kCVPixelBufferHeightKey, kCVPixelBufferIOSurfacePropertiesKey, kCVPixelBufferMetalCompatibilityKey}, *x[] = {n[0], n[1], n[2], io, kCFBooleanTrue};
    CFDictionaryRef a = CFDictionaryCreate(0, k, x, 5, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks); CVPixelBufferPoolCreate(0, 0, a, &d->pool); CFRelease(a); CFRelease(io); for (int i = 0; i < 3; i++) CFRelease(n[i]);
    d->pw = w; d->ph = h; d->pf = pf; if (!d->pool) return AVERROR(ENOMEM);
  }
  if (!d->sws || d->sw != f->width || d->sh != f->height || d->sf != f->format) {
    sws_freeContext(d->sws); d->sws = sws_getContext(w, h, f->format, w, h, deep ? AV_PIX_FMT_P010 : AV_PIX_FMT_NV12, SWS_BICUBIC, 0, 0, 0); if (!d->sws) return AVERROR(EINVAL);
    if (rgb) sws_setColorspaceDetails(d->sws, sws_getCoefficients(SWS_CS_ITU709), 1, sws_getCoefficients(SWS_CS_ITU709), 0, 0, 1 << 16, 1 << 16);
    d->sw = f->width; d->sh = f->height; d->sf = f->format;
  }
  if (CVPixelBufferPoolCreatePixelBuffer(0, d->pool, out)) return AVERROR(ENOMEM);
  CVPixelBufferLockBaseAddress(*out, 0); uint8_t *p[4] = {CVPixelBufferGetBaseAddressOfPlane(*out, 0), CVPixelBufferGetBaseAddressOfPlane(*out, 1)}; int l[4] = {(int)CVPixelBufferGetBytesPerRowOfPlane(*out, 0), (int)CVPixelBufferGetBytesPerRowOfPlane(*out, 1)};
  r = sws_scale(d->sws, (const uint8_t *const *)f->data, f->linesize, 0, h, p, l); CVPixelBufferUnlockBaseAddress(*out, 0);
  if (r < 0) { CVPixelBufferRelease(*out); *out = 0; return r; }
  describe(d, *out, f, rgb); return 0;
}
/* Puts two half pictures back together, only where a picture says it is made of two */
static int filter_open(cm_dec *d, AVFrame *f) {
  char a[256]; int r; AVFilterContext *y; AVRational tb = d->ic->streams[d->s]->time_base; avfilter_graph_free(&d->fg); d->fg = avfilter_graph_alloc(); if (!d->fg) return AVERROR(ENOMEM);
  snprintf(a, sizeof a, "video_size=%dx%d:pix_fmt=%d:time_base=%d/%d:pixel_aspect=%d/%d:colorspace=%d:range=%d", f->width, f->height, f->format, tb.num, tb.den, FFMAX(f->sample_aspect_ratio.num, 0), FFMAX(f->sample_aspect_ratio.den, 1), f->colorspace, f->color_range);
  CK(avfilter_graph_create_filter(&d->src, avfilter_get_by_name("buffer"), "in", a, 0, d->fg)); CK(avfilter_graph_create_filter(&y, avfilter_get_by_name("bwdif"), "y", "mode=send_frame:deint=interlaced", 0, d->fg));
  CK(avfilter_graph_create_filter(&d->snk, avfilter_get_by_name("buffersink"), "out", 0, 0, d->fg)); CK(avfilter_link(d->src, 0, y, 0)); CK(avfilter_link(y, 0, d->snk, 0)); CK(avfilter_graph_config(d->fg, 0)); d->fw = f->width; d->fh = f->height; d->ff = f->format;
end: return r;
}
static int next_picture(cm_dec *d) {
  int r;
  if (!interlaced(d->ic->streams[d->s]->codecpar)) return next(d);
  for (;;) {
    if (d->fg) { av_frame_unref(d->f); r = av_buffersink_get_frame(d->snk, d->f); if (r >= 0) { d->f->best_effort_timestamp = d->f->pts; return 0; } if (r == AVERROR_EOF) return 1; if (r != AVERROR(EAGAIN)) return r; }
    if (d->fdone) return 1;
    r = next(d); if (r < 0) return r;
    if (r == 1) { d->fdone = 1; if (!d->fg) return 1; CK(av_buffersrc_add_frame(d->src, 0)); continue; }
    d->f->pts = d->f->best_effort_timestamp;
    if (!d->fg || d->fw != d->f->width || d->fh != d->f->height || d->ff != d->f->format) CK(filter_open(d, d->f));
    CK(av_buffersrc_add_frame(d->src, d->f));
  }
end: return r;
}
int cm_dec_picture(cm_dec *d, CVPixelBufferRef *out, double *pts, double *dur) {
  *out = 0; AVStream *st = d->ic->streams[d->s]; double tb = av_q2d(st->time_base), fps = av_q2d(st->avg_frame_rate.num ? st->avg_frame_rate : (AVRational){25, 1});
  for (;;) {
    int r = next_picture(d);
    if (r < 0 && !d->soft && d->dc->hw_device_ctx && r != AVERROR(EIO)) {   /* the hardware gave up on this file: start again without it */
      d->soft = 1; avcodec_free_context(&d->dc); int e = open_codec(d); if (e < 0) return e; e = cm_dec_seek(d, FFMAX(0, d->last)); if (e < 0) return e; continue;
    }
    if (r) return r;
    AVFrame *f = d->f; *dur = f->duration > 0 ? f->duration * tb : 1 / fps; *pts = f->best_effort_timestamp == AV_NOPTS_VALUE ? (d->last < 0 ? 0 : d->last + *dur) : f->best_effort_timestamp * tb; d->last = *pts;
    if (f->format == AV_PIX_FMT_VIDEOTOOLBOX) { *out = CVPixelBufferRetain((CVPixelBufferRef)f->data[3]); describe(d, *out, f, 0); r = 0; } else r = convert(d, f, out);
    av_frame_unref(f); return r;
  }
}

void cm_sound_free(cm_sound *s) { av_freep(&s->data); s->cap = 0; }
int cm_dec_sound(cm_dec *d, cm_sound *s) {
  int r = next(d); if (r) return r;
  AVFrame *f = d->f; AVStream *st = d->ic->streams[d->s]; AVChannelLayout in = {0}, out = {0}; int n = f->ch_layout.nb_channels;
  if (f->ch_layout.order == AV_CHANNEL_ORDER_NATIVE) av_channel_layout_copy(&in, &f->ch_layout); else av_channel_layout_default(&in, n);
  if (in.order == AV_CHANNEL_ORDER_NATIVE && in.u.mask < (1 << 18)) av_channel_layout_copy(&out, &in); else av_channel_layout_default(&out, n <= 8 ? n : 2);
  if (!d->swr || d->srate != f->sample_rate || d->schan != n || d->sfmt != f->format || d->slay != in.u.mask) {
    swr_free(&d->swr); CK(swr_alloc_set_opts2(&d->swr, &out, AV_SAMPLE_FMT_FLT, f->sample_rate, &in, f->format, f->sample_rate, 0, 0)); CK(swr_init(d->swr));
    d->srate = f->sample_rate; d->schan = n; d->sfmt = f->format; d->slay = in.u.mask;
  }
  { int need = f->nb_samples * out.nb_channels; if (need > s->cap) { av_free(s->data); s->data = av_malloc_array(need, sizeof(float)); s->cap = s->data ? need : 0; if (!s->data) { r = AVERROR(ENOMEM); goto end; } } }
  uint8_t *o[1] = {(uint8_t *)s->data}; CK(swr_convert(d->swr, o, f->nb_samples, (const uint8_t **)f->extended_data, f->nb_samples));
  s->frames = r; s->channels = out.nb_channels; s->rate = f->sample_rate; s->mask = (uint32_t)out.u.mask;
  s->pts = f->best_effort_timestamp == AV_NOPTS_VALUE ? FFMAX(0, d->last) : f->best_effort_timestamp * av_q2d(st->time_base); d->last = s->pts + (double)f->nb_samples / f->sample_rate; r = 0;
end: av_channel_layout_uninit(&in); av_channel_layout_uninit(&out); av_frame_unref(f); return r;
}

const char *cm_dec_styles(cm_dec *d) { return (const char *)d->dc->subtitle_header; }
void cm_caption_free(cm_caption *c) { av_freep(&c->text); av_freep(&c->bgra); }
int cm_dec_caption(cm_dec *d, cm_caption *c) {
  AVStream *st = d->ic->streams[d->s]; memset(c, 0, sizeof *c);
  for (;;) {
    if (d->have) {
      c->start = d->sub_at + d->sub.start_display_time / 1000.0; c->end = d->sub.end_display_time == UINT32_MAX || d->sub.end_display_time <= d->sub.start_display_time ? -1 : d->sub_at + d->sub.end_display_time / 1000.0;
      if (d->rect >= (int)d->sub.num_rects) { int none = d->sub.num_rects == 0; avsubtitle_free(&d->sub); d->have = 0; if (none) return 0; continue; }
      AVSubtitleRect *q = d->sub.rects[d->rect++]; c->canvas_w = d->dc->width; c->canvas_h = d->dc->height;
      if (q->ass) { c->text = av_strdup(q->ass); return 0; }
      if (q->type == SUBTITLE_BITMAP && q->w > 0 && q->h > 0) {
        c->x = q->x; c->y = q->y; c->w = q->w; c->h = q->h; if (!(c->bgra = av_malloc_array((size_t)q->w * q->h, 4))) return AVERROR(ENOMEM); const uint32_t *pal = (const uint32_t *)q->data[1];
        for (int y = 0; y < q->h; y++) for (int x = 0; x < q->w; x++) { uint32_t v = pal[q->data[0][y * q->linesize[0] + x]], a = v >> 24; uint8_t *o = c->bgra + ((size_t)y * q->w + x) * 4; o[0] = (v & 255) * a / 255; o[1] = (v >> 8 & 255) * a / 255; o[2] = (v >> 16 & 255) * a / 255; o[3] = a; }
        return 0;
      }
      continue;
    }
    int r = av_read_frame(d->ic, d->p); if (r == AVERROR_EOF) return 1; if (r < 0) return r;
    if (d->p->stream_index == d->s) {
      int got = 0; d->sub_at = d->p->pts * av_q2d(st->time_base); double len = d->p->duration * av_q2d(st->time_base); r = avcodec_decode_subtitle2(d->dc, &d->sub, &got, d->p);
      if (r >= 0 && got) { d->have = 1; d->rect = 0; if (len > 0 && (d->sub.end_display_time == 0 || d->sub.end_display_time == UINT32_MAX)) d->sub.end_display_time = (uint32_t)(len * 1000); }
    }
    av_packet_unref(d->p);
  }
}
