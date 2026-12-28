// The app's side of the video reader. No video file is ever parsed here: every call is answered by a sandboxed process,
// and what comes back is checked as if it came from a stranger.
#include "wire.h"
#include <IOSurface/IOSurface.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <libgen.h>
#include <mach-o/dyld.h>
#include <mach/mach_vm.h>
#include <math.h>
#include <os/lock.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <sys/param.h>
#include <sys/wait.h>

int posix_spawnattr_set_registered_ports_np(posix_spawnattr_t *, mach_port_t[], uint32_t);
typedef struct { pid_t pid; int s, wait; mach_port_t port; uint8_t *shared; uint8_t *buf; size_t cap; } worker;
static int patience_ms = 30000;
struct cm_pool { os_unfair_lock l; int n, encodes; worker *idle[4]; };
static _Thread_local char last[128];
const char *cm_err(int e) { return e == CM_GONE ? "the video reader stopped" : last; }

// MARK: Starting and stopping

static const char *reader(void) {
  static char path[MAXPATHLEN]; static dispatch_once_t once;
  dispatch_once(&once, ^{
    char a[MAXPATHLEN], b[MAXPATHLEN]; uint32_t n = sizeof a; if (_NSGetExecutablePath(a, &n) || !realpath(a, b)) return;
    snprintf(path, sizeof path, "%s/VideoVaultReader", dirname(b));
#ifdef DEBUG
    /* tests run inside another program: look upward from the test bundle */
    Dl_info d; if (access(path, X_OK) && dladdr((void *)cm_err, &d) && realpath(d.dli_fname, a)) for (int i = 0; i < 5; i++) { char *u = dirname(a); memmove(a, u, strlen(u) + 1); snprintf(path, sizeof path, "%s/VideoVaultReader", a); if (!access(path, X_OK)) break; }
#endif
  });
  return path;
}
static void stop(worker *w) {
  if (!w) return; close(w->s); mach_vm_deallocate(mach_task_self(), (mach_vm_address_t)w->shared, W_SHARED); mach_port_mod_refs(mach_task_self(), w->port, MACH_PORT_RIGHT_RECEIVE, -1); pid_t p = w->pid; free(w->buf); free(w);
  kill(p, SIGKILL); dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ int s; while (waitpid(p, &s, 0) < 0 && errno == EINTR) {} });
}
static worker *start(int encodes) {
  int s[2]; if (socketpair(AF_UNIX, SOCK_STREAM, 0, s)) return 0;
  /* The reader gets its end as number 3. If it's 3 here already, macOS closes it on the way instead. */
  if (s[1] == 3) { int up = fcntl(3, F_DUPFD_CLOEXEC, 4); close(3); if ((s[1] = up) < 0) { close(s[0]); return 0; } }
  fcntl(s[0], F_SETFD, FD_CLOEXEC); fcntl(s[1], F_SETFD, FD_CLOEXEC); int on = 1, big = 1 << 20; setsockopt(s[0], SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on); setsockopt(s[1], SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
  for (int i = 0; i < 2; i++) { setsockopt(s[i], SOL_SOCKET, SO_SNDBUF, &big, sizeof big); setsockopt(s[i], SOL_SOCKET, SO_RCVBUF, &big, sizeof big); }
  mach_port_t port; if (mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &port)) { close(s[0]); close(s[1]); return 0; }
  mach_port_insert_right(mach_task_self(), port, port, MACH_MSG_TYPE_MAKE_SEND);
  posix_spawnattr_t a; posix_spawn_file_actions_t f; posix_spawnattr_init(&a); posix_spawn_file_actions_init(&f);
  /* it starts with this one socket and nothing else: no other open file, no environment */
  posix_spawnattr_setflags(&a, POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF); sigset_t all; sigfillset(&all); posix_spawnattr_setsigdefault(&a, &all);
  mach_vm_address_t shared = 0; memory_object_size_t size = W_SHARED; mach_port_t mem = 0;
  if (!mach_vm_allocate(mach_task_self(), &shared, W_SHARED, VM_FLAGS_ANYWHERE)) mach_make_memory_entry_64(mach_task_self(), &size, shared, VM_PROT_READ | VM_PROT_WRITE, &mem, 0);
  mach_port_t give[] = {port, mem}; posix_spawnattr_set_registered_ports_np(&a, give, 2);
  posix_spawn_file_actions_addopen(&f, 0, "/dev/null", O_RDONLY, 0); posix_spawn_file_actions_addopen(&f, 1, "/dev/null", O_WRONLY, 0);
#ifdef DEBUG
  posix_spawn_file_actions_adddup2(&f, 2, 2);
#else
  posix_spawn_file_actions_addopen(&f, 2, "/dev/null", O_WRONLY, 0);
#endif
  posix_spawn_file_actions_adddup2(&f, s[1], 3);
  char *v[] = {"VideoVaultReader", encodes ? "encode" : 0, 0}, *e[] = {0}; pid_t p; int r = !mem || size < W_SHARED ? ENOMEM : posix_spawn(&p, reader(), &f, &a, v, e);
  posix_spawnattr_destroy(&a); posix_spawn_file_actions_destroy(&f); close(s[1]); mach_port_deallocate(mach_task_self(), port); if (mem) mach_port_deallocate(mach_task_self(), mem);
  if (r) { if (shared) mach_vm_deallocate(mach_task_self(), shared, W_SHARED); close(s[0]); mach_port_mod_refs(mach_task_self(), port, MACH_PORT_RIGHT_RECEIVE, -1); return 0; }
  worker *w = calloc(1, sizeof *w); w->pid = p; w->s = s[0]; w->port = port; w->shared = (void *)shared; return w;
}
cm_pool *cm_pool_new(int encodes) { cm_pool *p = calloc(1, sizeof *p); p->encodes = encodes; p->l = OS_UNFAIR_LOCK_INIT; return p; }
void cm_pool_free(cm_pool *p) { if (!p) return; for (int i = 0; i < p->n; i++) stop(p->idle[i]); free(p); }
static worker *take(cm_pool *p) { worker *w = 0; if (p) { os_unfair_lock_lock(&p->l); if (p->n) w = p->idle[--p->n]; os_unfair_lock_unlock(&p->l); } return w ? w : start(p && p->encodes); }
static void give(cm_pool *p, worker *w) { if (!w) return; if (p) { os_unfair_lock_lock(&p->l); if (p->n < 4) { p->idle[p->n++] = w; w = 0; } os_unfair_lock_unlock(&p->l); } stop(w); }

// MARK: Asking

/// One request, answering the reader's own reads and writes along the way. On CM_GONE the reader can't be used again.
static int call(worker *w, int op, w_args a, const void *x, size_t xn, int src, const cm_io *io, int nio, uint8_t **out, size_t *on) {
  if (out) { *out = 0; *on = 0; } last[0] = 0; if (!w) return CM_GONE;
  /* A reader that goes silent is given up on. Only an original is read without going through here, and its drive may have to wake up first. */
  int wait = src >= 0 ? patience_ms * 6 : patience_ms; if (w->wait != wait) { struct timeval t = {wait / 1000, wait % 1000 * 1000}; setsockopt(w->s, SOL_SOCKET, SO_RCVTIMEO, &t, sizeof t); setsockopt(w->s, SOL_SOCKET, SO_SNDTIMEO, &t, sizeof t); w->wait = wait; }
  w_msg m = {W_CALL, op, 0, 0, sizeof a + xn};
  union { struct cmsghdr h; char b[CMSG_SPACE(sizeof(int))]; } c; struct iovec v = {&m, sizeof m}; struct msghdr mh = {.msg_iov = &v, .msg_iovlen = 1};
  if (src >= 0) { mh.msg_control = &c; mh.msg_controllen = sizeof c; c.h.cmsg_level = SOL_SOCKET; c.h.cmsg_type = SCM_RIGHTS; c.h.cmsg_len = CMSG_LEN(sizeof(int)); memcpy(CMSG_DATA(&c.h), &src, sizeof src); }
  ssize_t k; do k = sendmsg(w->s, &mh, 0); while (k < 0 && errno == EINTR); if (k != sizeof m) return CM_GONE;
  if (w_put(w->s, &a, sizeof a) || (xn && w_put(w->s, x, xn))) return CM_GONE;
  for (int refused = 0;;) {
    if (w_get(w->s, &m, sizeof m) || refused > 5000) return CM_GONE;   /* refusing it that often means it ignores being canceled */
    if (m.kind == W_DONE) {
      if (m.len > INT32_MAX || m.a > INT32_MAX || m.a < INT32_MIN || m.a == CM_GONE) return CM_GONE;
      if (m.a < 0) { if (m.len >= sizeof last || w_get(w->s, last, m.len)) return CM_GONE; last[m.len] = 0; for (char *p = last; *p; p++) if (*p < 32 || *p > 126) *p = '?'; return (int)m.a; }
      if (!m.len) return (int)m.a; if (!out) return CM_GONE;
      if (!(*out = malloc(m.len + 1))) return CM_GONE; if (w_get(w->s, *out, m.len)) { free(*out); *out = 0; return CM_GONE; } (*out)[m.len] = 0; *on = m.len; return (int)m.a;
    }
    if (m.op >= (uint32_t)nio) return CM_GONE; const cm_io *o = io + m.op; int64_t r = -1; size_t back = 0;
    if (m.kind == W_READ || m.kind == W_WRITE) {
      if (m.a < 1 || m.a > W_BIG || (m.kind == W_WRITE && m.a > W_SHARED ? m.len != (uint64_t)m.a : m.len)) return CM_GONE;
      if (w->cap < (size_t)m.a) { free(w->buf); w->cap = 0; if (!(w->buf = malloc(m.a))) return CM_GONE; w->cap = m.a; }
      if (m.kind == W_WRITE) { if (m.a <= W_SHARED) memcpy(w->buf, w->shared, m.a); else if (w_get(w->s, w->buf, m.a)) return CM_GONE; if (o->write) r = o->write(o->ctx, w->buf, (int)m.a); }
      else if (o->read) { r = o->read(o->ctx, w->buf, (int)m.a); if (r > m.a) return CM_GONE; if (r > 0) { if (m.a <= W_SHARED) memcpy(w->shared, w->buf, r); else back = r; } }
    } else if (m.kind == W_SEEK) { if (m.len) return CM_GONE; if (o->seek && m.a > -(1LL << 50) && m.a < 1LL << 50 && m.b >= 0 && m.b <= 0x10000) r = o->seek(o->ctx, m.a, (int)m.b); }
    else return CM_GONE;
    if (r < 0) refused++;
    w_msg y = {W_REPLY, 0, r, 0, back}; if (w_put(w->s, &y, sizeof y) || (back && w_put(w->s, w->buf, back))) return CM_GONE;
  }
}
/// The same, with a reader from the pool.
static int once(cm_pool *p, int op, w_args a, const void *x, size_t xn, int src, const cm_io *io, int nio, uint8_t **out, size_t *on) {
  worker *w = take(p); int r = call(w, op, a, x, xn, src, io, nio, out, on); if (r == CM_GONE) stop(w); else give(p, w); return r;
}

// MARK: Checking what comes back

static double real(double v, double lo, double hi, double other) { return isfinite(v) && v >= lo && v <= hi ? v : other; }
static int whole(int v, int lo, int hi) { return v < lo ? lo : v > hi ? hi : v; }
#define END(s) (s)[sizeof(s) - 1] = 0
#define LONG 1e9   /* seconds */
void cm_info_free(cm_info *i) { free(i->tracks); free(i->chapters); free(i->keyframes); i->tracks = 0; i->chapters = 0; i->keyframes = 0; i->ntracks = i->nchapters = i->nkeyframes = 0; }
static int take_info(uint8_t *b, size_t n, cm_info *i) {
  w_info h; if (n < sizeof h) return CM_GONE; memcpy(&h, b, sizeof h); const uint8_t *p = b + sizeof h;
  if (h.ntracks < 1 || h.ntracks > 10000 || h.nchapters < 0 || h.nchapters > 100000 || h.nkeyframes < 0 || h.nkeyframes > 50000000 || h.container < CM_MP4 || h.container > CM_MKV) return CM_GONE;
  size_t t = h.ntracks * sizeof(cm_track), c = h.nchapters * sizeof(cm_chapter), k = h.nkeyframes * sizeof(double); if (n != sizeof h + t + c + k) return CM_GONE;
  cm_info_free(i); i->container = h.container; i->has_companion = !!h.has_companion; i->duration = real(h.duration, 0, LONG, 0); i->ntracks = h.ntracks; i->nchapters = h.nchapters; i->nkeyframes = h.nkeyframes;
  i->tracks = malloc(t); memcpy(i->tracks, p, t); p += t; i->chapters = malloc(c + 1); memcpy(i->chapters, p, c); p += c; i->keyframes = malloc(k + 1); memcpy(i->keyframes, p, k);
  int bad = 0, comp = 0;
  for (int j = 0; j < i->ntracks; j++) { cm_track *x = &i->tracks[j]; END(x->codec); END(x->profile); END(x->language); END(x->title);
    if (x->kind < CM_VIDEO || x->kind > CM_FONT || x->place < CM_NOT_STORED || x->place > CM_COMPANION) bad = 1; if (x->place == CM_COMPANION) comp = 1;
    x->width = whole(x->width, 0, 1 << 16); x->height = whole(x->height, 0, 1 << 16); x->channels = whole(x->channels, 0, 256); x->sample_rate = whole(x->sample_rate, 0, 1 << 24); x->bit_depth = whole(x->bit_depth, 0, 64);
    x->hdr = whole(x->hdr, 0, 2); x->dolby_vision = whole(x->dolby_vision, 0, 255); x->fps = real(x->fps, 0, 10000, 0); }
  for (int j = 0; j < i->nchapters; j++) { cm_chapter *x = &i->chapters[j]; END(x->title); x->start = real(x->start, -LONG, LONG, 0); x->end = real(x->end, -LONG, LONG, 0); }
  for (int j = 0; j < i->nkeyframes; j++) i->keyframes[j] = real(i->keyframes[j], -LONG, LONG, 0);
  return bad || comp != i->has_companion ? CM_GONE : 0;
}

// MARK: Importing

static int ask_info(cm_src s, int op, w_args a, const cm_io *io, int nio, cm_info *i) {
  strlcpy(a.name, s.name ? s.name : "", sizeof a.name); uint8_t *b; size_t n; int r = once(s.pool, op, a, 0, 0, s.fd, io, nio, &b, &n);
  if (r >= 0) r = take_info(b, n, i); free(b); return r;
}
/* An encrypted original is the third stream, after the two copies. */
int cm_probe(cm_src s, cm_info *i) { memset(i, 0, sizeof *i); int e = !!s.io.read; cm_io io[] = {{0}, {0}, s.io}; return ask_info(s, OP_PROBE, (w_args){.i = {[7] = e}}, io, e ? 3 : 0, i); }
int cm_import(cm_src s, cm_io out, cm_io comp, int extra, cm_info *i) { int e = !!s.io.read; cm_io io[] = {out, comp, s.io}; return ask_info(s, OP_IMPORT, (w_args){.i = {extra, [7] = e}}, io, e ? 3 : comp.write ? 2 : 1, i); }
int cm_verify(cm_io in, int place, const cm_info *i) { return once(in.pool, OP_VERIFY, (w_args){.i = {place, i->container}}, i->tracks, i->ntracks * sizeof(cm_track), -1, &in, 1, 0, 0); }

// MARK: Playback

struct cm_dec { worker *w; cm_io io; int rotation; double aspect; char *styles; };
int cm_dec_open(cm_io io, int kind, int n, cm_dec **out) {
  *out = 0; uint8_t *b; size_t k; worker *w = take(io.pool); w_opened o; int r = call(w, OP_OPEN, (w_args){.i = {kind, n}}, 0, 0, -1, &io, 1, &b, &k);
  if (r >= 0 && k < sizeof o) r = CM_GONE; if (r < 0) { stop(w); free(b); return r; }
  memcpy(&o, b, sizeof o); cm_dec *d = calloc(1, sizeof *d); d->w = w; d->io = io; d->rotation = (whole(o.rotation, 0, 270) / 90) * 90; d->aspect = real(o.aspect, 0.01, 100, 16.0 / 9); d->styles = k > sizeof o ? strdup((char *)b + sizeof o) : 0;
  free(b); *out = d; return 0;
}
void cm_dec_close(cm_dec *d) { if (!d) return; if (d->io.pool && call(d->w, OP_CLOSE, (w_args){0}, 0, 0, -1, 0, 0, 0, 0) == 0) give(d->io.pool, d->w); else stop(d->w); free(d->styles); free(d); }
static int dcall(cm_dec *d, int op, w_args a, uint8_t **b, size_t *n) { int r = call(d->w, op, a, 0, 0, -1, &d->io, 1, b, n); if (r == CM_GONE) { stop(d->w); d->w = 0; } return r; }
int cm_dec_seek(cm_dec *d, double t) { int r = dcall(d, OP_SEEK_TO, (w_args){.d = {t}}, 0, 0); return r > 0 ? 0 : r; }
int cm_dec_rotation(cm_dec *d) { return d->rotation; }
double cm_dec_aspect(cm_dec *d) { return d->aspect; }
const char *cm_dec_styles(cm_dec *d) { return d->styles; }

static IOSurfaceRef surface(worker *w, uint64_t seq) {
  struct { w_surface m; char trailer[MAX_TRAILER_SIZE]; } b; memset(&b, 0, sizeof b);
  if (mach_msg(&b.m.h, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof b, w->port, 2000, 0)) return 0;
  int ok = b.m.h.msgh_bits & MACH_MSGH_BITS_COMPLEX && b.m.h.msgh_size == sizeof b.m && b.m.body.msgh_descriptor_count == 1 && b.m.surface.type == MACH_MSG_PORT_DESCRIPTOR && b.m.seq == seq;
  IOSurfaceRef s = ok ? IOSurfaceLookupFromMachPort(b.m.surface.name) : 0; mach_msg_destroy(&b.m.h); return s;
}
int cm_dec_picture(cm_dec *d, CVPixelBufferRef *out, double *pts, double *dur) {
  *out = 0; uint8_t *b; size_t n; int r = dcall(d, OP_PICTURE, (w_args){0}, &b, &n); if (r) { free(b); return r; }
  w_picture p; w_label l[W_LABELS]; IOSurfaceRef s = 0; if (n == sizeof p + sizeof l) { memcpy(&p, b, sizeof p); memcpy(l, b + sizeof p, sizeof l); s = surface(d->w, p.seq); } free(b);
  OSType f = s ? IOSurfaceGetPixelFormat(s) : 0;
  int ok = s && IOSurfaceGetWidth(s) == (size_t)p.w && IOSurfaceGetHeight(s) == (size_t)p.h && f == p.format && p.w > 0 && p.h > 0 && p.w <= 16384 && p.h <= 16384;

  if (ok) CVPixelBufferCreateWithIOSurface(0, s, 0, out);
  if (!*out) { stop(d->w); d->w = 0; return CM_GONE; }
  *pts = real(p.pts, -LONG, LONG, 0); *dur = real(p.duration, 0, 3600, 0.04);
  for (int i = 0; i < W_LABELS; i++) { CFTypeRef v = 0; if (l[i].len > sizeof l[i].v) continue;
    if (l[i].kind == 1 && i < 4) v = CFStringCreateWithBytes(0, l[i].v, l[i].len, kCFStringEncodingASCII, 0);
    if (l[i].kind == 2 && i >= 4 && i < 7) v = CFDataCreate(0, l[i].v, l[i].len);
    if (l[i].kind == 3 && i == 7) { int32_t x[2]; memcpy(x, l[i].v, 8); if (x[0] > 0 && x[1] > 0) { CFNumberRef h = CFNumberCreate(0, kCFNumberSInt32Type, x), y = CFNumberCreate(0, kCFNumberSInt32Type, x + 1);
      v = CFDictionaryCreate(0, (const void *[]){kCVImageBufferPixelAspectRatioHorizontalSpacingKey, kCVImageBufferPixelAspectRatioVerticalSpacingKey}, (const void *[]){h, y}, 2, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks); CFRelease(h); CFRelease(y); } }
    if (v) { CVBufferSetAttachment(*out, w_label_key(i), v, kCVAttachmentMode_ShouldPropagate); CFRelease(v); } }
  return 0;
}
int cm_dec_sound(cm_dec *d, cm_sound *s) {
  uint8_t *b; size_t n; int r = dcall(d, OP_SOUND, (w_args){0}, &b, &n); if (r) { free(b); return r; }
  w_sound w; if (n >= sizeof w) memcpy(&w, b, sizeof w);
  if (n < sizeof w || w.frames < 0 || w.frames > 1 << 24 || w.channels < 1 || w.channels > 64 || w.rate < 1000 || w.rate > 1536000 || n - sizeof w != (size_t)w.frames * w.channels * 4) { free(b); stop(d->w); d->w = 0; return CM_GONE; }
  memmove(b, b + sizeof w, n - sizeof w); free(s->data); s->data = (float *)b; s->cap = w.frames * w.channels; s->frames = w.frames; s->channels = w.channels; s->rate = w.rate; s->mask = w.mask; s->pts = real(w.pts, -LONG, LONG, 0); return 0;
}
void cm_sound_free(cm_sound *s) { free(s->data); s->data = 0; s->cap = 0; }
int cm_dec_caption(cm_dec *d, cm_caption *c) {
  memset(c, 0, sizeof *c); uint8_t *b; size_t n; int r = dcall(d, OP_CAPTION, (w_args){0}, &b, &n); if (r) { free(b); return r; }
  w_caption w; if (n >= sizeof w) memcpy(&w, b, sizeof w); size_t k = n - sizeof w;
  if (n < sizeof w || (w.has_picture && !w.has_text && (w.w < 1 || w.h < 1 || w.w > 16384 || w.h > 16384 || k != (size_t)w.w * w.h * 4))) { free(b); stop(d->w); d->w = 0; return CM_GONE; }
  c->start = real(w.start, -LONG, LONG, 0); c->end = real(w.end, -1, LONG, -1); c->x = whole(w.x, 0, 1 << 16); c->y = whole(w.y, 0, 1 << 16); c->canvas_w = whole(w.canvas_w, 0, 1 << 16); c->canvas_h = whole(w.canvas_h, 0, 1 << 16);
  if (w.has_text) c->text = strdup(k ? (char *)b + sizeof w : ""); else if (w.has_picture) { c->bgra = malloc(k); memcpy(c->bgra, b + sizeof w, k); c->w = w.w; c->h = w.h; }
  free(b); return 0;
}
void cm_caption_free(cm_caption *c) { free(c->text); free(c->bgra); c->text = 0; c->bgra = 0; }

// MARK: Streaming

void cm_buf_free(cm_buf *b) { free(b->data); b->data = 0; b->size = 0; }
static void codec(char *s, size_t n) { s[n - 1] = 0; for (; *s; s++) if (!strchr("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.-", *s)) { *s = 0; return; } }   /* it goes into a playlist */
int cm_out_info(cm_io in, char video[64], int *level, cm_out_track *t, int max, int *nt) {
  uint8_t *b; size_t n; int r = once(in.pool, OP_INFO, (w_args){0}, 0, 0, -1, &in, 1, &b, &n); *nt = 0; w_streams s; if (r < 0) return r;
  if (n >= sizeof s) memcpy(&s, b, sizeof s);
  if (n < sizeof s || s.n < 0 || s.n > max || n != sizeof s + s.n * sizeof *t) { free(b); return CM_GONE; }
  codec(s.video, sizeof s.video); memcpy(video, s.video, 64); *level = whole(s.level, 0, 10000); memcpy(t, b + sizeof s, s.n * sizeof *t); *nt = s.n; free(b);
  for (int i = 0; i < s.n; i++) { codec(t[i].codec, sizeof t[i].codec); t[i].channels = whole(t[i].channels, 0, 64); t[i].rate = whole(t[i].rate, 0, 1536000); t[i].start = real(t[i].start, -LONG, LONG, 0); t[i].end = real(t[i].end, -LONG, LONG, 0); }
  return r;
}
static int piece(cm_io in, int op, w_args a, cm_buf *out) { uint8_t *b; size_t n; int r = once(in.pool, op, a, 0, 0, -1, &in, 1, &b, &n); if (r < 0) return r; out->data = b; out->size = (int)n; return r; }
int cm_out_copy(cm_io in, int kind, int n, int init, double t0, double t1, cm_buf *out) { return piece(in, OP_COPY, (w_args){.i = {kind, n, init}, .d = {t0, t1}}, out); }
int cm_out_video(cm_io in, int init, double t0, double t1, int w, int h, int64_t rate, double fps, int ten, int sdr, cm_buf *out) { return piece(in, OP_VIDEO, (w_args){.i = {init, w, h, ten, sdr}, .l = {rate}, .d = {t0, t1, fps}}, out); }
int cm_out_audio(cm_io in, int n, int aac, int ch, int rate, int init, int64_t s0, int64_t s1, cm_buf *out) { return piece(in, OP_AUDIO, (w_args){.i = {n, aac, ch, rate, init}, .l = {s0, s1}}, out); }

#ifdef DEBUG
void cm_patience(int ms) { patience_ms = ms; }
#endif
int cm_reader_escapes(const char *file) { return once(0, OP_SELFTEST, (w_args){.i = {getpid()}}, file, strlen(file), -1, 0, 0, 0, 0); }
