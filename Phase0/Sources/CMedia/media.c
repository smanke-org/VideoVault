#include "CMedia.h"
#include <libavformat/avformat.h>
#include <libavcodec/avcodec.h>
#include <libavfilter/avfilter.h>
#include <libavfilter/buffersink.h>
#include <libavfilter/buffersrc.h>
#include <libavutil/opt.h>
#include <libavutil/avstring.h>
#include <libavutil/hwcontext.h>
#include <libavutil/audio_fifo.h>
#include <libswresample/swresample.h>
#define CK(x) do { if ((r = (x)) < 0) { goto end; } } while (0)
void cm_free(cm_buf *b) { av_free(b->data); b->data = 0; b->size = 0; }
const char *cm_err(int e) { static _Thread_local char s[128]; av_strerror(e, s, 128); return s; }
static int rd(void *o, uint8_t *b, int n) { cm_io *i = o; int r = i->read(i->ctx, b, n); return r == 0 ? AVERROR_EOF : r < 0 ? AVERROR(EIO) : r; }
static int wr(void *o, const uint8_t *b, int n) { cm_io *i = o; return i->write(i->ctx, b, n) < 0 ? AVERROR(EIO) : n; }
static int64_t sk(void *o, int64_t p, int w) { cm_io *i = o; return i->seek(i->ctx, p, w); }

/* MKV stores times in whole milliseconds and no decode times. TrueHD frames are 0.83 ms, so their times collide.
   Audio times are rebuilt from sample counts, and video decode times from the sorted display times. */
typedef struct { int64_t next, last; int64_t heap[64]; int n, delay, seen; int64_t first, dur; } fix;
static int frame_samples(AVCodecParameters *c, AVPacket *p) { /* DTS does not declare its frame length, so decode one */
  AVCodecContext *d = avcodec_alloc_context3(avcodec_find_decoder(c->codec_id)); AVFrame *f = av_frame_alloc(); int n = 0;
  if (avcodec_parameters_to_context(d, c) >= 0 && avcodec_open2(d, 0, 0) >= 0 && avcodec_send_packet(d, p) >= 0 && avcodec_receive_frame(d, f) >= 0) n = f->nb_samples;
  av_frame_free(&f); avcodec_free_context(&d); return n;
}
static void fix_audio(fix *x, AVPacket *p, AVCodecParameters *c, AVRational itb, AVRational otb) {
  int64_t ts = av_rescale_q(p->pts != AV_NOPTS_VALUE ? p->pts : p->dts, itb, otb); int d = av_get_audio_frame_duration2(c, p->size); if (d <= 0) d = c->frame_size; if (d <= 0) d = c->frame_size = frame_samples(c, p);
  if (!x->seen) { x->next = ts; x->seen = 1; }
  if (ts != AV_NOPTS_VALUE && ts > x->next + c->sample_rate / 50) x->next = ts; /* a real gap */
  p->pts = p->dts = x->next; p->duration = d; x->next += d;
}
static int fix_video(fix *x, AVPacket *p) {
  int64_t dts; if (p->pts == AV_NOPTS_VALUE) p->pts = p->dts; if (!x->seen) { x->first = p->pts; x->last = INT64_MIN; }
  int i = x->n++; if (i >= 63) return AVERROR_INVALIDDATA; while (i > 0 && x->heap[i-1] > p->pts) { x->heap[i] = x->heap[i-1]; i--; } x->heap[i] = p->pts;
  if (x->seen < x->delay) dts = x->first - (x->delay - x->seen) * x->dur;
  else { dts = x->heap[0]; memmove(x->heap, x->heap + 1, --x->n * sizeof(int64_t)); }
  x->seen++; if (dts <= x->last) dts = x->last + 1; if (dts > p->pts) return AVERROR_INVALIDDATA; x->last = p->dts = dts; return 0;
}
int cm_import(const char *src, cm_io out, double *keys, int max, int *nkeys, double *duration) {
  *nkeys = 0; *duration = 0;
  fix *fx = 0;
  int r = 0, *map = 0; AVFormatContext *ic = 0, *oc = 0; AVPacket *p = av_packet_alloc(); AVDictionary *o = 0;
  CK(avformat_open_input(&ic, src, 0, 0)); CK(avformat_find_stream_info(ic, 0));
  CK(avformat_alloc_output_context2(&oc, 0, "mp4", 0));
  oc->strict_std_compliance = -2;
  oc->pb = avio_alloc_context(av_malloc(1 << 20), 1 << 20, 1, &out, 0, wr, sk); oc->flags |= AVFMT_FLAG_CUSTOM_IO;
  map = av_malloc_array(ic->nb_streams, sizeof(int)); fx = av_calloc(ic->nb_streams, sizeof(fix));
  for (unsigned i = 0; i < ic->nb_streams; i++) {
    AVCodecParameters *c = ic->streams[i]->codecpar; map[i] = -1;
    if (c->codec_type != AVMEDIA_TYPE_VIDEO && c->codec_type != AVMEDIA_TYPE_AUDIO) continue;
    AVStream *s = avformat_new_stream(oc, 0); map[i] = s->index;
    CK(avcodec_parameters_copy(s->codecpar, c));
    s->codecpar->codec_tag = c->codec_id == AV_CODEC_ID_HEVC ? MKTAG('h','v','c','1') : 0;
    s->time_base = c->codec_type == AVMEDIA_TYPE_AUDIO ? (AVRational){1, c->sample_rate} : ic->streams[i]->time_base; s->avg_frame_rate = ic->streams[i]->avg_frame_rate;
    if (c->codec_type == AVMEDIA_TYPE_AUDIO && !s->codecpar->frame_size) s->codecpar->frame_size = av_get_audio_frame_duration2(c, 0);
    fx[i].delay = c->video_delay; if (s->avg_frame_rate.num) fx[i].dur = av_rescale_q(1, av_inv_q(s->avg_frame_rate), ic->streams[i]->time_base);
  }
  CK(avformat_write_header(oc, &o));
  while ((r = av_read_frame(ic, p)) >= 0) {
    int m = map[p->stream_index];
    if (m >= 0) { AVStream *z = ic->streams[p->stream_index];
      if (z->codecpar->codec_type == AVMEDIA_TYPE_AUDIO) { AVRational t = {1, z->codecpar->sample_rate}; fix_audio(&fx[p->stream_index], p, z->codecpar, z->time_base, t); av_packet_rescale_ts(p, t, oc->streams[m]->time_base); }
      else { CK(fix_video(&fx[p->stream_index], p)); double t = p->pts * av_q2d(z->time_base); if ((p->flags & AV_PKT_FLAG_KEY) && *nkeys < max) keys[(*nkeys)++] = t;
        t += av_q2d(av_inv_q(z->avg_frame_rate)); if (t > *duration) *duration = t; av_packet_rescale_ts(p, z->time_base, oc->streams[m]->time_base); }
      p->stream_index = m; p->pos = -1; CK(av_interleaved_write_frame(oc, p)); } else av_packet_unref(p);
  }
  if (r != AVERROR_EOF) goto end;
  CK(av_write_trailer(oc)); avio_flush(oc->pb); r = oc->pb->error;
end:
  if (oc) { if (oc->pb) { av_freep(&oc->pb->buffer); avio_context_free(&oc->pb); } avformat_free_context(oc); }
  avformat_close_input(&ic); av_packet_free(&p); av_free(map); av_free(fx); av_dict_free(&o); return r;
}

static int op(cm_io *in, AVFormatContext **ic) {
  *ic = avformat_alloc_context(); 
  (*ic)->pb = avio_alloc_context(av_malloc(1 << 16), 1 << 16, 0, in, rd, 0, sk); (*ic)->flags |= AVFMT_FLAG_CUSTOM_IO;
  return avformat_open_input(ic, 0, 0, 0);
}
static void cl(AVFormatContext **ic) { if (!*ic) return; AVIOContext *pb = (*ic)->pb; avformat_close_input(ic); if (pb) { av_freep(&pb->buffer); avio_context_free(&pb); } }
static int nth(AVFormatContext *c, enum AVMediaType t, int n) { for (unsigned i = 0; i < c->nb_streams; i++) if (c->streams[i]->codecpar->codec_type == t && n-- == 0) return i; return AVERROR_STREAM_NOT_FOUND; }

int cm_audio_codec(cm_io in, int n, char *out, int cap) {
  AVFormatContext *ic = 0; int r; out[0] = 0; CK(op(&in, &ic)); int a; CK(a = nth(ic, AVMEDIA_TYPE_AUDIO, n));
  av_strlcpy(out, avcodec_get_name(ic->streams[a]->codecpar->codec_id), cap);
end: cl(&ic); return r;
}

/* fragmented MP4 output into memory */
static int mo(AVFormatContext **oc) { int r = avformat_alloc_output_context2(oc, 0, "mp4", 0); if (r < 0) return r; (*oc)->strict_std_compliance = -2; (*oc)->avoid_negative_ts = AVFMT_AVOID_NEG_TS_DISABLED; return avio_open_dyn_buf(&(*oc)->pb); }
static int hdr(AVFormatContext *oc) { AVDictionary *d = 0; av_dict_set(&d, "movflags", "empty_moov+default_base_moof+frag_custom+frag_discont+skip_trailer", 0); av_dict_set(&d, "use_editlist", "0", 0); int r = avformat_write_header(oc, &d); av_dict_free(&d); return r; }
#define OFFSET 10
static int put(AVFormatContext *oc, AVPacket *p) { int64_t o = av_rescale_q(OFFSET, (AVRational){1, 1}, oc->streams[0]->time_base); p->pts += o; p->dts += o; p->stream_index = 0; p->pos = -1; int r = av_write_frame(oc, p); av_packet_unref(p); return r; }
static void take(AVFormatContext *oc, cm_buf *b) { b->size = avio_close_dyn_buf(oc->pb, &b->data); oc->pb = 0; }
static int cut(AVFormatContext *oc) { cm_buf b; avio_flush(oc->pb); take(oc, &b); av_free(b.data); return avio_open_dyn_buf(&oc->pb); }
static void mfree(AVFormatContext *oc) { if (!oc) return; if (oc->pb) { cm_buf b; take(oc, &b); av_free(b.data); } avformat_free_context(oc); }

static enum AVPixelFormat hw(AVCodecContext *c, const enum AVPixelFormat *f) { for (; *f != AV_PIX_FMT_NONE; f++) if (*f == AV_PIX_FMT_VIDEOTOOLBOX) return *f; return AV_PIX_FMT_NONE; }

int cm_video(cm_io in, int init, double t0, double t1, int height, int64_t bitrate, int sdr, cm_buf *out) {
  AVFormatContext *ic = 0, *oc = 0; AVPacket *p = av_packet_alloc(); AVFrame *f = av_frame_alloc(), *g = av_frame_alloc();
  AVCodecContext *dc = 0, *ec = 0; AVFilterGraph *fg = 0; AVFilterContext *src = 0, *snk = 0; AVBufferRef *dev = 0; int r, v, done = 0;
  CK(op(&in, &ic)); CK(v = nth(ic, AVMEDIA_TYPE_VIDEO, 0)); AVStream *is = ic->streams[v];
  for (unsigned i = 0; i < ic->nb_streams; i++) if ((int)i != v) ic->streams[i]->discard = AVDISCARD_ALL;
  AVRational tb = is->time_base; int64_t a = llrint(t0 / av_q2d(tb)), b = llrint(t1 / av_q2d(tb));
  CK(mo(&oc)); AVStream *os = avformat_new_stream(oc, 0);
  if (!height) {
    CK(avcodec_parameters_copy(os->codecpar, is->codecpar)); os->codecpar->codec_tag = is->codecpar->codec_id == AV_CODEC_ID_HEVC ? MKTAG('h','v','c','1') : 0;
    os->time_base = tb; CK(hdr(oc)); if (init) { avio_flush(oc->pb); take(oc, out); r = 0; goto end; } CK(cut(oc));
    CK(avformat_seek_file(ic, v, INT64_MIN, a, a, 0)); int in_seg = 0;
    while ((r = av_read_frame(ic, p)) >= 0) {
      if (p->stream_index != v) { av_packet_unref(p); continue; }
      if (p->flags & AV_PKT_FLAG_KEY) { if (p->pts >= b) break; if (p->pts >= a) in_seg = 1; }
      if (!in_seg) { av_packet_unref(p); continue; }
      av_packet_rescale_ts(p, tb, os->time_base); CK(put(oc, p));
    }
    if (r < 0 && r != AVERROR_EOF) goto end;
    CK(av_write_frame(oc, 0)); avio_flush(oc->pb); take(oc, out); r = 0; goto end;
  }
  const AVCodec *d = avcodec_find_decoder(is->codecpar->codec_id); dc = avcodec_alloc_context3(d); CK(avcodec_parameters_to_context(dc, is->codecpar));
  dc->pkt_timebase = tb; CK(av_hwdevice_ctx_create(&dev, AV_HWDEVICE_TYPE_VIDEOTOOLBOX, 0, 0, 0)); dc->hw_device_ctx = av_buffer_ref(dev); dc->get_format = hw; dc->extra_hw_frames = 8;
  CK(avcodec_open2(dc, d, 0)); CK(avformat_seek_file(ic, v, INT64_MIN, a, a, 0));
  int eof = 0; const AVRational etb = {1, 90000};
  while (!done) {
    r = avcodec_receive_frame(dc, f);
    if (r == AVERROR(EAGAIN)) {
      if (eof) break;
      r = av_read_frame(ic, p);
      if (r == AVERROR_EOF) { eof = 1; CK(avcodec_send_packet(dc, 0)); continue; } if (r < 0) goto end;
      if (p->stream_index == v) { r = avcodec_send_packet(dc, p); if (r < 0 && r != AVERROR_INVALIDDATA) goto end; }
      av_packet_unref(p); continue;
    }
    if (r == AVERROR_EOF) break; if (r < 0) goto end;
    if (f->best_effort_timestamp < a) { av_frame_unref(f); continue; }
    if (f->best_effort_timestamp >= b) { av_frame_unref(f); done = 1; }
    else {
      f->pts = f->best_effort_timestamp;
      if (!ec) {
        char s[256]; fg = avfilter_graph_alloc(); src = avfilter_graph_alloc_filter(fg, avfilter_get_by_name("buffer"), "in");
        AVBufferSrcParameters *bp = av_buffersrc_parameters_alloc(); bp->format = f->format; bp->width = f->width; bp->height = f->height; bp->time_base = tb; bp->hw_frames_ctx = f->hw_frames_ctx; bp->color_space = f->colorspace; bp->color_range = f->color_range;
        r = av_buffersrc_parameters_set(src, bp); av_free(bp); CK(r); CK(avfilter_init_str(src, 0));
        AVFilterContext *sc; snprintf(s, 256, "w=-2:h=%d%s", height, sdr ? ":color_matrix=bt709:color_primaries=bt709:color_transfer=bt709" : ""); CK(avfilter_graph_create_filter(&sc, avfilter_get_by_name("scale_vt"), "sc", s, 0, fg));
        CK(avfilter_graph_create_filter(&snk, avfilter_get_by_name("buffersink"), "out", 0, 0, fg)); CK(avfilter_link(src, 0, sc, 0)); CK(avfilter_link(sc, 0, snk, 0)); CK(avfilter_graph_config(fg, 0));
        const AVCodec *e = avcodec_find_encoder_by_name("hevc_videotoolbox"); ec = avcodec_alloc_context3(e);
        ec->width = av_buffersink_get_w(snk); ec->height = av_buffersink_get_h(snk); ec->pix_fmt = AV_PIX_FMT_VIDEOTOOLBOX; ec->hw_frames_ctx = av_buffer_ref(av_buffersink_get_hw_frames_ctx(snk));
        ec->time_base = etb; ec->framerate = is->avg_frame_rate; ec->bit_rate = bitrate; ec->rc_max_rate = bitrate * 3 / 2; ec->gop_size = 1000; ec->max_b_frames = 0; ec->flags |= AV_CODEC_FLAG_GLOBAL_HEADER;
        ec->color_primaries = sdr ? AVCOL_PRI_BT709 : f->color_primaries; ec->color_trc = sdr ? AVCOL_TRC_BT709 : f->color_trc; ec->colorspace = sdr ? AVCOL_SPC_BT709 : f->colorspace; ec->color_range = f->color_range; ec->codec_tag = MKTAG('h','v','c','1');
        av_opt_set_int(ec->priv_data, "realtime", 0, 0); CK(avcodec_open2(ec, e, 0));
        CK(avcodec_parameters_from_context(os->codecpar, ec)); os->codecpar->codec_tag = MKTAG('h','v','c','1'); os->time_base = etb; CK(hdr(oc)); if (init) { avio_flush(oc->pb); take(oc, out); r = 0; goto end; } CK(cut(oc));
      }
      CK(av_buffersrc_add_frame(src, f)); CK(av_buffersink_get_frame(snk, g)); g->pts = av_rescale_q(g->pts, tb, etb); g->pict_type = AV_PICTURE_TYPE_NONE;
      CK(avcodec_send_frame(ec, g)); av_frame_unref(g);
    }
    while (ec && (r = avcodec_receive_packet(ec, p)) >= 0) { av_packet_rescale_ts(p, etb, os->time_base); CK(put(oc, p)); }
  }
  if (!ec) { r = AVERROR_INVALIDDATA; goto end; }
  CK(avcodec_send_frame(ec, 0)); while ((r = avcodec_receive_packet(ec, p)) >= 0) { av_packet_rescale_ts(p, etb, os->time_base); CK(put(oc, p)); }
  CK(av_write_frame(oc, 0)); avio_flush(oc->pb); take(oc, out); r = 0;
end:
  mfree(oc); cl(&ic); av_packet_free(&p); av_frame_free(&f); av_frame_free(&g); avcodec_free_context(&dc); avcodec_free_context(&ec); avfilter_graph_free(&fg); av_buffer_unref(&dev); return r;
}

int cm_audio(cm_io in, int track, int aac, int init, int64_t s0, int64_t s1, cm_buf *out) {
  /* AAC frames overlap, so encode a little extra on both sides and keep only this segment's frames */
  const int64_t w0 = s0, w1 = s1; if (aac) { s0 = FFMAX(0, s0 - 4096); s1 += 4096; }
  const enum AVSampleFormat sf = aac ? AV_SAMPLE_FMT_FLTP : AV_SAMPLE_FMT_S32; const int fs = aac ? 1024 : 4096;
  AVFormatContext *ic = 0, *oc = 0; AVPacket *p = av_packet_alloc(); AVFrame *f = av_frame_alloc(), *g = 0; AVCodecContext *dc = 0, *ec = 0; SwrContext *sw = 0; AVAudioFifo *q = 0; int r, a, eof = 0; int64_t next = s0;
  CK(op(&in, &ic)); CK(a = nth(ic, AVMEDIA_TYPE_AUDIO, track)); AVStream *is = ic->streams[a];
  for (unsigned i = 0; i < ic->nb_streams; i++) if ((int)i != a) ic->streams[i]->discard = AVDISCARD_ALL;
  const AVCodec *d = avcodec_find_decoder(is->codecpar->codec_id); dc = avcodec_alloc_context3(d); CK(avcodec_parameters_to_context(dc, is->codecpar)); dc->pkt_timebase = is->time_base; CK(avcodec_open2(dc, d, 0));
  int rate = is->codecpar->sample_rate; AVRational stb = {1, rate};
  const AVCodec *e = aac ? avcodec_find_encoder_by_name("aac") : avcodec_find_encoder(AV_CODEC_ID_FLAC); ec = avcodec_alloc_context3(e); ec->sample_rate = rate; ec->sample_fmt = sf; ec->time_base = stb; if (aac) ec->bit_rate = 160000; else { ec->bits_per_raw_sample = 24; ec->frame_size = 4096; } ec->flags |= AV_CODEC_FLAG_GLOBAL_HEADER; if (!aac) ec->compression_level = 2;
  if (aac) av_channel_layout_default(&ec->ch_layout, 2); else CK(av_channel_layout_copy(&ec->ch_layout, &is->codecpar->ch_layout)); CK(avcodec_open2(ec, e, 0));
  CK(mo(&oc)); AVStream *os = avformat_new_stream(oc, 0); CK(avcodec_parameters_from_context(os->codecpar, ec)); os->time_base = stb; CK(hdr(oc)); if (init) { avio_flush(oc->pb); take(oc, out); r = 0; goto end; } CK(cut(oc));
  /* start early so the decoder has a sync point before the first wanted sample */
  int64_t from = av_rescale_q(FFMAX(0, s0 - rate / 4), stb, is->time_base); CK(avformat_seek_file(ic, a, INT64_MIN, from, from, 0));
  q = av_audio_fifo_alloc(sf, ec->ch_layout.nb_channels, 65536);
  while (next < s1) {
    r = avcodec_receive_frame(dc, f);
    if (r == AVERROR(EAGAIN)) { r = av_read_frame(ic, p); if (r == AVERROR_EOF) { if (eof) break; eof = 1; avcodec_send_packet(dc, 0); continue; } if (r < 0) goto end;
      if (p->stream_index == a) { r = avcodec_send_packet(dc, p); if (r < 0 && r != AVERROR_INVALIDDATA) goto end; } av_packet_unref(p); continue; }
    if (r == AVERROR_EOF) break; if (r < 0) goto end;
    int64_t pos = av_rescale_q(f->best_effort_timestamp, is->time_base, stb);
    if (!sw) { CK(swr_alloc_set_opts2(&sw, &ec->ch_layout, sf, rate, &f->ch_layout, f->format, rate, 0, 0)); CK(swr_init(sw)); }
    if (pos + f->nb_samples > next) {
      int ch = ec->ch_layout.nb_channels; AVFrame *c = av_frame_alloc(); c->nb_samples = f->nb_samples; c->format = sf; c->sample_rate = rate; av_channel_layout_copy(&c->ch_layout, &ec->ch_layout);
      r = av_frame_get_buffer(c, 0); if (r >= 0) r = swr_convert(sw, c->data, c->nb_samples, (const uint8_t **)f->extended_data, f->nb_samples);
      if (r >= 0) { int skip = (int)FFMAX(0, next - pos), n = (int)FFMIN(f->nb_samples - skip, s1 - next); void *b[8] = {0}; int pl = aac ? ch : 1;
        for (int i = 0; i < pl; i++) b[i] = c->data[i] + (size_t)skip * 4 * (aac ? 1 : ch); av_audio_fifo_write(q, b, n); next += n; }
      av_frame_free(&c); if (r < 0) goto end;
    }
    av_frame_unref(f);
  }
  int64_t pts = s0;
  while (av_audio_fifo_size(q) > 0) {
    g = av_frame_alloc(); g->nb_samples = FFMIN(fs, av_audio_fifo_size(q)); g->format = sf; g->sample_rate = rate; av_channel_layout_copy(&g->ch_layout, &ec->ch_layout); CK(av_frame_get_buffer(g, 0));
    av_audio_fifo_read(q, (void **)g->data, g->nb_samples); g->pts = pts; pts += g->nb_samples; CK(avcodec_send_frame(ec, g)); av_frame_free(&g);
    while ((r = avcodec_receive_packet(ec, p)) >= 0) { if (aac && (p->pts < w0 || p->pts >= w1)) { av_packet_unref(p); continue; } av_packet_rescale_ts(p, stb, os->time_base); CK(put(oc, p)); }
  }
  avcodec_send_frame(ec, 0); while ((r = avcodec_receive_packet(ec, p)) >= 0) { if (p->size) { if (aac && (p->pts < w0 || p->pts >= w1)) { av_packet_unref(p); continue; } av_packet_rescale_ts(p, stb, os->time_base); CK(put(oc, p)); } av_packet_unref(p); }
  CK(av_write_frame(oc, 0)); avio_flush(oc->pb); take(oc, out); r = 0;
end:
  mfree(oc); cl(&ic); av_packet_free(&p); av_frame_free(&f); av_frame_free(&g); avcodec_free_context(&dc); avcodec_free_context(&ec); swr_free(&sw); av_audio_fifo_free(q); return r;
}
void cm_quiet(void) { av_log_set_level(AV_LOG_ERROR); }
