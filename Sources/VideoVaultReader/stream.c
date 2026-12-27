#include "CMedia.h"
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/audio_fifo.h>
#include <libavutil/avstring.h>
#include <libavutil/hwcontext.h>
#include <libavutil/intreadwrite.h>
#include <libavutil/opt.h>
#include <libswresample/swresample.h>
#include <VideoToolbox/VideoToolbox.h>
#include <math.h>
#define CK(x) do { r = (x); if (r < 0) goto end; } while (0)
/* Added to every time, so nothing before zero has to be cut. Players only look at differences. */
#define OFFSET 10

void cm_buf_free(cm_buf *b) { av_freep(&b->data); b->size = 0; }
static int rd(void *o, uint8_t *b, int n) { cm_io *i = o; int r = i->read(i->ctx, b, n); return r == 0 ? AVERROR_EOF : r < 0 ? AVERROR(EIO) : r; }
static int64_t sk(void *o, int64_t p, int w) { cm_io *i = o; return i->seek(i->ctx, p, w & ~AVSEEK_FORCE); }
static int op(cm_io *in, AVFormatContext **ic) {
  AVIOContext *pb = avio_alloc_context(av_malloc(1 << 16), 1 << 16, 0, in, rd, 0, sk);
  *ic = avformat_alloc_context(); (*ic)->pb = pb; (*ic)->flags |= AVFMT_FLAG_CUSTOM_IO;
  int r = avformat_open_input(ic, 0, 0, 0); if (r < 0) { av_freep(&pb->buffer); avio_context_free(&pb); } return r;
}
static void cl(AVFormatContext **ic) { if (!*ic) return; AVIOContext *pb = (*ic)->pb; avformat_close_input(ic); if (pb) { av_freep(&pb->buffer); avio_context_free(&pb); } }
static int only(AVFormatContext *c, enum AVMediaType t, int n) {
  int s = AVERROR_STREAM_NOT_FOUND;
  for (unsigned i = 0; i < c->nb_streams; i++) { AVStream *x = c->streams[i]; if (s < 0 && x->codecpar->codec_type == t && !(x->disposition & AV_DISPOSITION_ATTACHED_PIC) && n-- == 0) s = i; else x->discard = AVDISCARD_ALL; }
  return s;
}
static int mo(AVFormatContext **oc) { int r = avformat_alloc_output_context2(oc, 0, "mp4", 0); if (r < 0) return r; (*oc)->strict_std_compliance = -2; (*oc)->avoid_negative_ts = AVFMT_AVOID_NEG_TS_DISABLED; return avio_open_dyn_buf(&(*oc)->pb); }
static int hdr(AVFormatContext *oc) { AVDictionary *d = 0; av_dict_set(&d, "movflags", "delay_moov+default_base_moof+frag_custom+frag_discont+skip_trailer", 0); av_dict_set(&d, "use_editlist", "0", 0); int r = avformat_write_header(oc, &d); av_dict_free(&d); return r; }
static int put(AVFormatContext *oc, AVPacket *p) { int64_t o = av_rescale_q(OFFSET, (AVRational){1, 1}, oc->streams[0]->time_base); p->pts += o; p->dts += o; p->stream_index = 0; p->pos = -1; int r = av_write_frame(oc, p); av_packet_unref(p); return r; }
static void mfree(AVFormatContext *oc) { if (!oc) return; if (oc->pb) { uint8_t *b; avio_close_dyn_buf(oc->pb, &b); av_free(b); } avformat_free_context(oc); }
/* Ends the piece and keeps either the header in front of the first fragment, or the fragments. */
static int finish(AVFormatContext *oc, int init, cm_buf *out) {
  int r = av_write_frame(oc, 0); if (r >= 0) r = av_write_frame(oc, 0); if (r < 0) return r;
  uint8_t *b; int n = avio_close_dyn_buf(oc->pb, &b), at = 0; oc->pb = 0;
  while (at + 8 <= n && memcmp(b + at + 4, "moof", 4)) { uint32_t s = AV_RB32(b + at); if (s < 8) { at = n; break; } at += s; }
  if (at >= n || !at) { av_free(b); return AVERROR_INVALIDDATA; }
  int size = init ? at : n - at; out->data = av_malloc(size); if (!out->data) { av_free(b); return AVERROR(ENOMEM); }
  memcpy(out->data, init ? b : b + at, size); out->size = size; av_free(b); return 0;
}

static int copyable(AVCodecParameters *c) {
  if (c->codec_id == AV_CODEC_ID_AC3 || c->codec_id == AV_CODEC_ID_EAC3) return 1;
  return c->codec_id == AV_CODEC_ID_AAC && c->extradata_size >= 2 && c->extradata[0] >> 3 == 2 && c->ch_layout.nb_channels <= 6;
}
int cm_out_info(cm_io in, char video[64], int *level, cm_out_track *audio, int max, int *na) {
  AVFormatContext *ic = 0; AVPacket *p = av_packet_alloc(); int r, v = -1; *na = 0; video[0] = 0; *level = 0; int map[64];
  CK(op(&in, &ic));
  for (unsigned i = 0; i < ic->nb_streams && i < 64; i++) {
    AVStream *s = ic->streams[i]; AVCodecParameters *c = s->codecpar; const uint8_t *x = c->extradata; map[i] = -1;
    if (c->codec_type == AVMEDIA_TYPE_VIDEO && v < 0 && !(s->disposition & AV_DISPOSITION_ATTACHED_PIC)) {
      v = i; int plain = c->field_order == AV_FIELD_UNKNOWN || c->field_order == AV_FIELD_PROGRESSIVE;
      if (plain && c->codec_id == AV_CODEC_ID_H264 && c->extradata_size > 8 && x[0] == 1 && (x[1] == 66 || x[1] == 77 || x[1] == 88 || x[1] == 100)) { snprintf(video, 64, "avc1.%02X%02X%02X", x[1], x[2], x[3]); *level = x[3] * 3; }
      if (plain && c->codec_id == AV_CODEC_ID_HEVC && c->extradata_size > 22 && x[0] == 1 && ((x[1] & 31) == 1 || (x[1] & 31) == 2)) {
        uint32_t f = AV_RB32(x + 2), g = 0; for (int b = 0; b < 32; b++) if (f >> b & 1) g |= 1u << (31 - b);
        int n = snprintf(video, 64, "hvc1.%d.%X.%c%d", x[1] & 31, g, x[1] & 32 ? 'H' : 'L', x[12]), last = 5; while (last >= 0 && !x[6 + last]) last--;
        for (int b = 0; b <= last; b++) n += snprintf(video + n, 64 - n, ".%X", x[6 + b]); *level = x[12];
      }
      s->discard = AVDISCARD_ALL;
    } else if (c->codec_type == AVMEDIA_TYPE_AUDIO && *na < max) {
      cm_out_track *t = audio + *na; map[i] = (*na)++; memset(t, 0, sizeof *t); t->channels = c->ch_layout.nb_channels; t->rate = c->sample_rate; t->start = -1;
      if (copyable(c)) av_strlcpy(t->codec, c->codec_id == AV_CODEC_ID_AAC ? "mp4a.40.2" : c->codec_id == AV_CODEC_ID_AC3 ? "ac-3" : "ec-3", 64);
    } else s->discard = AVDISCARD_ALL;
  }
  if (v < 0) { r = AVERROR_STREAM_NOT_FOUND; goto end; }
  /* Where each sound track begins and ends: a piece without sound can't be sent untouched. */
  for (int pass = 0; pass < 2; pass++) {
    if (pass) { int64_t d = ic->duration > 0 ? ic->duration : 0; if (av_seek_frame(ic, -1, FFMAX(0, d - 5 * AV_TIME_BASE), AVSEEK_FLAG_BACKWARD) < 0) break; }
    int n = 0;
    while (av_read_frame(ic, p) >= 0) {
      int m = p->stream_index < 64 ? map[p->stream_index] : -1;
      if (m >= 0 && p->pts != AV_NOPTS_VALUE) { double t = p->pts * av_q2d(ic->streams[p->stream_index]->time_base); if (audio[m].start < 0) audio[m].start = t; audio[m].end = FFMAX(audio[m].end, t); }
      av_packet_unref(p); if (!pass) { int all = 1; for (int i = 0; i < *na; i++) all &= audio[i].start >= 0; if (all || ++n > 2000) break; }
    }
  }
  r = 0;
end: cl(&ic); av_packet_free(&p); return r;
}

static int by_time(const void *a, const void *b) { int64_t x = *(int64_t *)a, y = *(int64_t *)b; return x < y ? -1 : x > y; }
int cm_out_copy(cm_io in, int kind, int n, int init, double t0, double t1, cm_buf *out) {
  AVFormatContext *ic = 0, *oc = 0; AVPacket *p = av_packet_alloc(), **q = 0; int r, s, nq = 0, cap = 0, on = 0; int64_t *order = 0;
  CK(op(&in, &ic)); CK(s = only(ic, kind == CM_VIDEO ? AVMEDIA_TYPE_VIDEO : AVMEDIA_TYPE_AUDIO, n)); AVStream *is = ic->streams[s]; AVRational tb = is->time_base;
  int64_t a = llrint(t0 / av_q2d(tb)), b = llrint(t1 / av_q2d(tb)), first = AV_NOPTS_VALUE, start = 0; int seen = 0;
  if (kind == CM_AUDIO) { while ((r = av_read_frame(ic, p)) >= 0) { if (p->stream_index == s && p->pts != AV_NOPTS_VALUE) { first = p->pts; if (++seen == 2) start = p->pts; } av_packet_unref(p); if (seen == 4) break; } if (r == AVERROR_EOF && seen) r = 0; if (r < 0) goto end; }
  CK(avformat_seek_file(ic, s, INT64_MIN, a, a, 0));
  while ((r = av_read_frame(ic, p)) >= 0) {
    if (p->stream_index != s || p->pts == AV_NOPTS_VALUE) { av_packet_unref(p); continue; }
    if (kind == CM_VIDEO) { if (p->flags & AV_PKT_FLAG_KEY) { if (p->pts >= b) break; if (p->pts >= a) on = 1; } } else { if (p->pts >= b) break; on = p->pts >= a; }
    if (!on) { av_packet_unref(p); continue; }
    if (nq == cap) { cap = cap ? cap * 2 : 256; AVPacket **z = av_realloc_array(q, cap, sizeof *q); if (!z) { r = AVERROR(ENOMEM); goto end; } q = z; }
    q[nq++] = av_packet_clone(p); av_packet_unref(p);
    if (init && kind == CM_AUDIO && nq >= 8) break;
    if (init && kind == CM_VIDEO) break;
  }
  if (r < 0 && r != AVERROR_EOF) goto end;
  if (!nq) { r = AVERROR_EOF; goto end; }
  CK(mo(&oc)); AVStream *os = avformat_new_stream(oc, 0); CK(avcodec_parameters_copy(os->codecpar, is->codecpar)); os->codecpar->codec_tag = is->codecpar->codec_id == AV_CODEC_ID_HEVC ? MKTAG('h','v','c','1') : 0;
  os->sample_aspect_ratio = is->sample_aspect_ratio;
  if (kind == CM_VIDEO) {
    /* Decode times are missing in some files, so make them: the pictures' own times in order, moved back far enough. */
    AVRational fr = is->avg_frame_rate.num > 0 ? is->avg_frame_rate : (AVRational){24, 1}, etb = {1, 90000}; int64_t d = av_rescale_q(1, av_inv_q(fr), etb);
    os->time_base = etb; CK(hdr(oc)); order = av_malloc_array(nq, sizeof *order);
    for (int i = 0; i < nq; i++) order[i] = q[i]->pts = av_rescale_q(q[i]->pts, tb, etb);
    qsort(order, nq, sizeof *order, by_time);
    for (int i = 0; i < nq; i++) { q[i]->dts = order[i] - 16 * d; q[i]->duration = i + 1 < nq ? order[i + 1] - order[i] : d; av_packet_rescale_ts(q[i], etb, os->time_base); CK(put(oc, q[i])); }
  } else {
    /* Times rounded to milliseconds would leave tiny gaps, so count whole frames. The first frame's own time is often off, so a later one sets the grid. */
    int rate = is->codecpar->sample_rate, fs = is->codecpar->codec_id == AV_CODEC_ID_AAC ? 1024 : 1536; AVRational stb = {1, rate}; int64_t base = av_rescale_q(first, tb, stb);
    if (is->codecpar->codec_id == AV_CODEC_ID_EAC3 && seen == 4) { int64_t x = av_rescale_q(first - start, tb, stb) / 2; fs = x < 384 ? 256 : x < 640 ? 512 : x < 1150 ? 768 : 1536; }
    os->codecpar->frame_size = fs; os->time_base = stb; CK(hdr(oc)); int64_t last = INT64_MIN;
    for (int i = 0; i < nq; i++) {
      int64_t t = av_rescale_q(q[i]->pts, tb, stb), g = base + llrint((double)(t - base) / fs) * fs; if (llabs(g - t) > fs / 3) g = t; if (last != INT64_MIN && g < last + fs) g = last + fs; last = g;
      q[i]->pts = q[i]->dts = g; q[i]->duration = fs; av_packet_rescale_ts(q[i], stb, os->time_base); CK(put(oc, q[i]));
    }
  }
  r = finish(oc, init, out);
end:
  for (int i = 0; i < nq; i++) av_packet_free(&q[i]); av_free(q); av_free(order); mfree(oc); cl(&ic); av_packet_free(&p); return r;
}

static int code(CVPixelBufferRef b, CFStringRef k, int (*f)(CFStringRef), int none) { CFTypeRef v = CVBufferCopyAttachment(b, k, 0); if (!v) return none; int c = f(v); CFRelease(v); return c > 0 ? c : none; }
int cm_out_video(cm_io in, int init, double t0, double t1, int w, int h, int64_t bitrate, double fps, int ten, int sdr, cm_buf *out) {
  cm_dec *d = 0; AVFormatContext *oc = 0; AVCodecContext *ec = 0; AVBufferRef *dev = 0, *fr = 0; AVFrame *g = av_frame_alloc(); AVPacket *p = av_packet_alloc(); AVStream *os = 0;
  VTPixelTransferSessionRef ts = 0; VTPixelRotationSessionRef rs = 0; CVPixelBufferRef b = 0, held = 0, mid = 0; const AVRational etb = {1, 90000}; int r, sent = 0, rot = 0; int64_t last = INT64_MIN;
  CK(cm_dec_open(in, CM_VIDEO, 0, &d)); rot = cm_dec_rotation(d); if (t0 > 0) CK(cm_dec_seek(d, t0));
  if (VTPixelTransferSessionCreate(0, &ts)) { r = AVERROR_EXTERNAL; goto end; } VTSessionSetProperty(ts, kVTPixelTransferPropertyKey_ScalingMode, kVTScalingMode_Normal);
  const double slack = 0.0005;
  for (int end = 0; !end;) {
    double pts = 0, dur = 0; r = cm_dec_picture(d, &b, &pts, &dur); if (r < 0) goto end;
    if (r == 1 || pts >= t1 - slack) {   /* past the piece; a gap with no picture at all shows the one before it, or the next */
      end = 1; if (sent) break; if (held) { if (b) CVPixelBufferRelease(b); b = held; held = 0; } if (!b) { r = AVERROR_EOF; goto end; } pts = t0;
    } else if (pts < t0 - slack) { if (held) CVPixelBufferRelease(held); held = b; b = 0; continue; }
    if (!ec) {
      CK(av_hwdevice_ctx_create(&dev, AV_HWDEVICE_TYPE_VIDEOTOOLBOX, 0, 0, 0)); fr = av_hwframe_ctx_alloc(dev); AVHWFramesContext *fc = (void *)fr->data;
      fc->format = AV_PIX_FMT_VIDEOTOOLBOX; fc->sw_format = ten ? AV_PIX_FMT_P010 : AV_PIX_FMT_NV12; fc->width = w; fc->height = h; CK(av_hwframe_ctx_init(fr));
      const AVCodec *e = avcodec_find_encoder_by_name("hevc_videotoolbox"); if (!e) { r = AVERROR_ENCODER_NOT_FOUND; goto end; } ec = avcodec_alloc_context3(e);
      ec->width = w; ec->height = h; ec->pix_fmt = AV_PIX_FMT_VIDEOTOOLBOX; ec->hw_frames_ctx = av_buffer_ref(fr); ec->time_base = etb; ec->framerate = av_d2q(fps > 0 ? fps : 24, 100000);
      ec->bit_rate = bitrate; ec->rc_max_rate = bitrate * 3 / 2; ec->gop_size = 1000; ec->max_b_frames = 0; ec->flags |= AV_CODEC_FLAG_GLOBAL_HEADER; ec->codec_tag = MKTAG('h','v','c','1'); ec->color_range = AVCOL_RANGE_MPEG; ec->sample_aspect_ratio = (AVRational){1, 1};
      ec->color_primaries = sdr ? AVCOL_PRI_BT709 : code(b, kCVImageBufferColorPrimariesKey, CVColorPrimariesGetIntegerCodePointForString, AVCOL_PRI_BT709);
      ec->color_trc = sdr ? AVCOL_TRC_BT709 : code(b, kCVImageBufferTransferFunctionKey, CVTransferFunctionGetIntegerCodePointForString, AVCOL_TRC_BT709);
      ec->colorspace = sdr ? AVCOL_SPC_BT709 : code(b, kCVImageBufferYCbCrMatrixKey, CVYCbCrMatrixGetIntegerCodePointForString, AVCOL_SPC_BT709);
      VTSessionSetProperty(ts, kVTPixelTransferPropertyKey_DestinationColorPrimaries, CVColorPrimariesGetStringForIntegerCodePoint(ec->color_primaries));
      VTSessionSetProperty(ts, kVTPixelTransferPropertyKey_DestinationTransferFunction, CVTransferFunctionGetStringForIntegerCodePoint(ec->color_trc));
      VTSessionSetProperty(ts, kVTPixelTransferPropertyKey_DestinationYCbCrMatrix, CVYCbCrMatrixGetStringForIntegerCodePoint(ec->colorspace));
      CK(avcodec_open2(ec, e, 0)); CK(mo(&oc)); os = avformat_new_stream(oc, 0); CK(avcodec_parameters_from_context(os->codecpar, ec)); os->codecpar->codec_tag = MKTAG('h','v','c','1'); os->time_base = etb; CK(hdr(oc));
    }
    CK(av_hwframe_get_buffer(fr, g, 0)); CVPixelBufferRef to = (CVPixelBufferRef)g->data[3];
    if (rot) {
      int turned = rot % 180 != 0;
      if (!mid) { const void *k[] = {kCVPixelBufferIOSurfacePropertiesKey}, *v[] = {CFDictionaryCreate(0, 0, 0, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks)}; CFDictionaryRef o = CFDictionaryCreate(0, k, v, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        int e = CVPixelBufferCreate(0, turned ? h : w, turned ? w : h, CVPixelBufferGetPixelFormatType(to), o, &mid); CFRelease(o); CFRelease(v[0]); if (e || VTPixelRotationSessionCreate(0, &rs)) { r = AVERROR_EXTERNAL; goto end; }
        VTSessionSetProperty(rs, kVTPixelRotationPropertyKey_Rotation, rot == 90 ? kVTRotation_CW90 : rot == 180 ? kVTRotation_180 : kVTRotation_CCW90); }
      if (VTPixelTransferSessionTransferImage(ts, b, mid) || VTPixelRotationSessionRotateImage(rs, mid, to)) { r = AVERROR_EXTERNAL; goto end; }
    } else if (VTPixelTransferSessionTransferImage(ts, b, to)) { r = AVERROR_EXTERNAL; goto end; }
    CVPixelBufferRelease(b); b = 0;
    g->pts = FFMAX(llrint(pts * 90000), last + 1); last = g->pts; g->duration = llrint(dur * 90000); g->pict_type = AV_PICTURE_TYPE_NONE; g->color_primaries = ec->color_primaries; g->color_trc = ec->color_trc; g->colorspace = ec->colorspace; g->color_range = ec->color_range;
    CK(avcodec_send_frame(ec, g)); av_frame_unref(g); sent++;
    while ((r = avcodec_receive_packet(ec, p)) >= 0) { av_packet_rescale_ts(p, etb, os->time_base); CK(put(oc, p)); }
    if (init) break;
  }
  CK(avcodec_send_frame(ec, 0)); while ((r = avcodec_receive_packet(ec, p)) >= 0) { av_packet_rescale_ts(p, etb, os->time_base); CK(put(oc, p)); }
  r = finish(oc, init, out);
end:
  if (b) CVPixelBufferRelease(b); if (held) CVPixelBufferRelease(held); if (mid) CVPixelBufferRelease(mid);
  if (ts) { VTPixelTransferSessionInvalidate(ts); CFRelease(ts); } if (rs) { VTPixelRotationSessionInvalidate(rs); CFRelease(rs); }
  mfree(oc); av_packet_free(&p); av_frame_free(&g); avcodec_free_context(&ec); av_buffer_unref(&fr); av_buffer_unref(&dev); cm_dec_close(d); return r;
}

int cm_out_audio(cm_io in, int n, int aac, int channels, int rate, int init, int64_t s0, int64_t s1, cm_buf *out) {
  /* AAC frames overlap, so encode a little extra on both sides and keep only this piece's frames */
  const int64_t w0 = s0, w1 = s1; if (aac) { s0 = FFMAX(0, s0 - 4096); s1 += 4096; }
  const enum AVSampleFormat sf = aac ? AV_SAMPLE_FMT_FLTP : AV_SAMPLE_FMT_S32; const int fs = aac ? 1024 : 4096; const AVRational stb = {1, rate};
  AVFormatContext *ic = 0, *oc = 0; AVPacket *p = av_packet_alloc(); AVFrame *f = av_frame_alloc(), *g = 0; AVCodecContext *dc = 0, *ec = 0; SwrContext *sw = 0; AVAudioFifo *q = 0; AVChannelLayout was = {0};
  uint8_t **tmp = 0; int tcap = 0, r, a, eof = 0, bad = 0, wfmt = -1, wrate = 0; int64_t next = s0, at = 0;
  const AVCodec *e = aac ? avcodec_find_encoder_by_name("aac") : avcodec_find_encoder(AV_CODEC_ID_FLAC); ec = avcodec_alloc_context3(e); ec->sample_rate = rate; ec->sample_fmt = sf; ec->time_base = stb; ec->flags |= AV_CODEC_FLAG_GLOBAL_HEADER; av_channel_layout_default(&ec->ch_layout, channels);
  if (aac) ec->bit_rate = 160000; else { ec->bits_per_raw_sample = 24; ec->frame_size = fs; ec->compression_level = 2; } CK(avcodec_open2(ec, e, 0));
  CK(mo(&oc)); AVStream *os = avformat_new_stream(oc, 0); CK(avcodec_parameters_from_context(os->codecpar, ec)); os->time_base = stb; CK(hdr(oc));
  q = av_audio_fifo_alloc(sf, channels, 65536); const int planes = aac ? channels : 1, step = aac ? 4 : 4 * channels;
  if (init) s1 = s0;
  else {
    CK(op(&in, &ic)); CK(a = only(ic, AVMEDIA_TYPE_AUDIO, n)); AVStream *is = ic->streams[a]; const AVCodec *d = avcodec_find_decoder(is->codecpar->codec_id); if (!d) { r = AVERROR_DECODER_NOT_FOUND; goto end; }
    dc = avcodec_alloc_context3(d); CK(avcodec_parameters_to_context(dc, is->codecpar)); dc->pkt_timebase = is->time_base; CK(avcodec_open2(dc, d, 0));
    /* start early so the decoder has a sync point, and the resampler its run-up, before the first wanted sample */
    int64_t from = av_rescale_q(FFMAX(0, s0 - rate / 4), stb, is->time_base); CK(avformat_seek_file(ic, a, INT64_MIN, from, from, 0));
    while (next < s1) {
      r = avcodec_receive_frame(dc, f);
      if (r == AVERROR(EAGAIN)) { r = av_read_frame(ic, p); if (r == AVERROR_EOF) { if (eof) break; eof = 1; avcodec_send_packet(dc, 0); continue; } if (r < 0) goto end;
        if (p->stream_index == a) { r = avcodec_send_packet(dc, p); if (r < 0 && (r != AVERROR_INVALIDDATA || ++bad > 200)) { av_packet_unref(p); goto end; } } av_packet_unref(p); continue; }
      if (r == AVERROR_EOF) break; if (r == AVERROR_INVALIDDATA && ++bad < 200) continue; if (r < 0) goto end;
      int64_t pos = f->best_effort_timestamp == AV_NOPTS_VALUE ? at : av_rescale_q(f->best_effort_timestamp, is->time_base, stb);
      if (!sw || f->format != wfmt || f->sample_rate != wrate || av_channel_layout_compare(&f->ch_layout, &was)) {
        AVChannelLayout from = {0}; if (f->ch_layout.order == AV_CHANNEL_ORDER_UNSPEC) av_channel_layout_default(&from, f->ch_layout.nb_channels); else av_channel_layout_copy(&from, &f->ch_layout);
        swr_free(&sw); r = swr_alloc_set_opts2(&sw, &ec->ch_layout, sf, rate, &from, f->format, f->sample_rate, 0, 0); av_channel_layout_uninit(&from); CK(r); CK(swr_init(sw)); at = pos; wfmt = f->format; wrate = f->sample_rate; av_channel_layout_copy(&was, &f->ch_layout);
      } else { int64_t due = at + swr_get_delay(sw, rate); if (llabs(pos - due) > rate / 50) { CK(swr_init(sw)); at = pos; } }   /* a real gap in the file */
      int room = swr_get_out_samples(sw, f->nb_samples) + 32; if (room > tcap) { if (tmp) av_freep(&tmp[0]); av_freep(&tmp); CK(av_samples_alloc_array_and_samples(&tmp, 0, channels, room, sf, 0)); tcap = room; }
      int got; CK(got = swr_convert(sw, tmp, room, (const uint8_t **)f->extended_data, f->nb_samples)); av_frame_unref(f);
      if (at > next) { int64_t hole = FFMIN(at, s1) - next; while (hole > 0) { uint8_t *z[8]; int c = (int)FFMIN(hole, 4096); static const uint8_t zero[4096 * 4 * 8]; for (int i = 0; i < planes; i++) z[i] = (uint8_t *)zero; av_audio_fifo_write(q, (void **)z, c); next += c; hole -= c; } }
      int64_t skip = next - at; at += got; if (skip < got && next < s1) { int c = (int)FFMIN(got - skip, s1 - next); void *z[8]; for (int i = 0; i < planes; i++) z[i] = tmp[i] + skip * step; av_audio_fifo_write(q, z, c); next += c; }
    }
  }
  int64_t pts = s0; if (init) next = s0;
  for (;;) {   /* silence fills up a track that ends early */
    int have = av_audio_fifo_size(q); int64_t want = init ? (pts == s0 ? fs : 0) : FFMIN(fs, s1 - pts); if (want <= 0) break;
    g = av_frame_alloc(); g->nb_samples = (int)want; g->format = sf; g->sample_rate = rate; av_channel_layout_copy(&g->ch_layout, &ec->ch_layout); CK(av_frame_get_buffer(g, 0));
    av_samples_set_silence(g->data, 0, (int)want, channels, sf); if (have) av_audio_fifo_read(q, (void **)g->data, (int)FFMIN(have, want)); g->pts = pts; pts += want; CK(avcodec_send_frame(ec, g)); av_frame_free(&g);
    while ((r = avcodec_receive_packet(ec, p)) >= 0) { if (!init && aac && (p->pts < w0 || p->pts >= w1)) { av_packet_unref(p); continue; } av_packet_rescale_ts(p, stb, os->time_base); CK(put(oc, p)); }
  }
  avcodec_send_frame(ec, 0); while ((r = avcodec_receive_packet(ec, p)) >= 0) { if (p->size && (init || !aac || (p->pts >= w0 && p->pts < w1))) { av_packet_rescale_ts(p, stb, os->time_base); CK(put(oc, p)); } av_packet_unref(p); }
  r = finish(oc, init, out);
end:
  if (tmp) av_freep(&tmp[0]); av_freep(&tmp); av_channel_layout_uninit(&was); mfree(oc); cl(&ic); av_packet_free(&p); av_frame_free(&f); av_frame_free(&g); avcodec_free_context(&dc); avcodec_free_context(&ec); swr_free(&sw); av_audio_fifo_free(q); return r;
}
