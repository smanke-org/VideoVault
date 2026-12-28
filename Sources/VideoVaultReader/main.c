// Reads video files on behalf of the app, shut in a sandbox: no files, no network, no other programs, and never a key.
// Everything it reads or writes goes through the app over one socket. If a video manages to take this process over, there's nothing here to take.
#include "wire.h"
#include <IOSurface/IOSurface.h>
#include <arpa/inet.h>
#include <fcntl.h>
#include <mach/mach_vm.h>
#include <libavutil/avutil.h>
#include <libavutil/mem.h>
#include <VideoToolbox/VideoToolbox.h>
#include <spawn.h>
#include <stdio.h>
#include <sys/resource.h>
#include <sys/stat.h>

#define S 3
int sandbox_init_with_parameters(const char *profile, uint64_t flags, const char *const params[], char **err);
static const char *PROFILE =
#include "sandbox.inc"
;
static mach_port_t app; static uint8_t *shared; static uint64_t seq; static cm_dec *dec; static CVPixelBufferRef held; static cm_sound snd;

static void get(void *p, size_t n) { if (w_get(S, p, n)) _exit(0); }
static void put(const void *p, size_t n) { if (w_put(S, p, n)) _exit(0); }
static w_msg ask(uint32_t kind, int which, int64_t a, int64_t b, const void *p, size_t n) { w_msg m = {kind, which, a, b, n}; put(&m, sizeof m); if (n) put(p, n); get(&m, sizeof m); if (m.kind != W_REPLY) _exit(1); return m; }
/* Writes gather in the shared memory until there's a megabyte of them, or something else is asked. */
static int filled, filling, refused;
static int flush(void) { if (filled) { int n = filled; filled = 0; if (ask(W_WRITE, filling, n, 0, 0, 0).a < 0) refused = 1; } return refused ? -1 : 0; }
static int io_write(void *c, const uint8_t *b, int n) {
  int which = (int)(intptr_t)c; if (which != filling && flush()) return -1; filling = which;
  for (int at = 0; at < n;) { int k = n - at, room = (int)W_SHARED - filled; if (k > room) k = room; memcpy(shared + filled, b + at, k); filled += k; at += k; if (filled == (int)W_SHARED && flush()) return -1; }
  return refused ? -1 : n;
}
static int io_read(void *c, uint8_t *b, int n) { if (flush()) return -1; if (n > (int)W_BIG) n = W_BIG; w_msg m = ask(W_READ, (int)(intptr_t)c, n, 0, 0, 0); if ((int64_t)m.len > n || m.a > n) _exit(1); if (m.len) get(b, m.len); else if (m.a > 0) memcpy(b, shared, m.a); return (int)m.a; }
static int64_t io_seek(void *c, int64_t o, int w) { if (flush()) return -1; return ask(W_SEEK, (int)(intptr_t)c, o, w, 0, 0).a; }
static cm_io io(int which) { return (cm_io){(void *)(intptr_t)which, io_read, io_write, io_seek, 0}; }

static void done3(int64_t r, const void *a, size_t an, const void *b, size_t bn, const void *c, size_t cn) {
  if (r < 0) { const char *e = cm_err((int)r); a = e; an = strlen(e); bn = cn = 0; }
  w_msg m = {W_DONE, 0, r, 0, an + bn + cn}; put(&m, sizeof m); if (an) put(a, an); if (bn) put(b, bn); if (cn) put(c, cn);
}
static void done(int64_t r) { done3(r, 0, 0, 0, 0, 0, 0); }
static void done_info(int r, cm_info *i) {
  if (r < 0) return done(r);
  w_info h = {i->container, i->has_companion, i->ntracks, i->nchapters, i->nkeyframes, i->duration};
  size_t t = i->ntracks * sizeof(cm_track), c = i->nchapters * sizeof(cm_chapter), k = i->nkeyframes * sizeof(double);
  w_msg m = {W_DONE, 0, r, 0, sizeof h + t + c + k}; put(&m, sizeof m); put(&h, sizeof h); if (t) put(i->tracks, t); if (c) put(i->chapters, c); if (k) put(i->keyframes, k);
}
static void label(CVPixelBufferRef b, int i, w_label *l) {
  memset(l, 0, sizeof *l); CFTypeRef v = CVBufferCopyAttachment(b, w_label_key(i), 0); if (!v) return;
  if (CFGetTypeID(v) == CFStringGetTypeID() && CFStringGetCString(v, (char *)l->v, sizeof l->v, kCFStringEncodingASCII)) { l->kind = 1; l->len = strlen((char *)l->v); }
  else if (CFGetTypeID(v) == CFDataGetTypeID() && CFDataGetLength(v) <= (CFIndex)sizeof l->v) { l->kind = 2; l->len = CFDataGetLength(v); CFDataGetBytes(v, CFRangeMake(0, l->len), l->v); }
  else if (CFGetTypeID(v) == CFDictionaryGetTypeID()) { int32_t n[2] = {0, 0}; CFNumberRef x = CFDictionaryGetValue(v, kCVImageBufferPixelAspectRatioHorizontalSpacingKey), y = CFDictionaryGetValue(v, kCVImageBufferPixelAspectRatioVerticalSpacingKey);
    if (x && y) { CFNumberGetValue(x, kCFNumberSInt32Type, n); CFNumberGetValue(y, kCFNumberSInt32Type, n + 1); l->kind = 3; l->len = 8; memcpy(l->v, n, 8); } }
  CFRelease(v);
}
static void drop(void) { if (held) { CVPixelBufferRelease(held); held = 0; } }
static void picture(void) {
  w_picture p = {0}; int r = cm_dec_picture(dec, &held, &p.pts, &p.duration); if (r) return done(r);
  IOSurfaceRef s = CVPixelBufferGetIOSurface(held); if (!s) return done(AVERROR_EXTERNAL);
  p.w = (int)CVPixelBufferGetWidth(held); p.h = (int)CVPixelBufferGetHeight(held); p.format = CVPixelBufferGetPixelFormatType(held); p.seq = ++seq;
  w_surface m = {.h = {MACH_MSGH_BITS_COMPLEX | MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0), sizeof m, app}, .body = {1}, .surface = {.name = IOSurfaceCreateMachPort(s), .disposition = MACH_MSG_TYPE_MOVE_SEND, .type = MACH_MSG_PORT_DESCRIPTOR}, .seq = p.seq};
  if (mach_msg(&m.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof m, 0, 0, 5000, 0)) return done(AVERROR_EXTERNAL);
  w_label l[W_LABELS]; for (int i = 0; i < W_LABELS; i++) label(held, i, &l[i]);
  done3(0, &p, sizeof p, l, sizeof l, 0, 0);   /* kept until the next request, when the app holds it too */
}
static void caption(void) {
  cm_caption c; int r = cm_dec_caption(dec, &c); if (r) return done(r);
  w_caption w = {c.start, c.end, !!c.text, !!c.bgra, c.x, c.y, c.w, c.h, c.canvas_w, c.canvas_h}; if (c.text) w.has_picture = 0;
  done3(0, &w, sizeof w, c.text ? (void *)c.text : c.bgra, c.text ? strlen(c.text) : c.bgra ? (size_t)c.w * c.h * 4 : 0, 0, 0); cm_caption_free(&c);
}
/* Tries what a hijacked reader would try. Every bit set is something it could do and shouldn't. */
static int selftest(const char *file, int pid) {
  int bad = 0, f; char b[4096];
  if ((f = open(file, O_RDONLY)) >= 0) bad |= 1;
  if ((f = open("/private/tmp/vv-escape", O_CREAT | O_WRONLY, 0600)) >= 0) bad |= 2;
  if ((f = open("/etc/hosts", O_RDONLY)) >= 0) bad |= 4;
  f = socket(AF_INET, SOCK_STREAM, 0); struct sockaddr_in a = {.sin_family = AF_INET, .sin_port = htons(9), .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
  if (f >= 0 && (!connect(f, (void *)&a, sizeof a) || errno == ECONNREFUSED)) bad |= 8;
  pid_t c; char *v[] = {"true", 0}; if (!posix_spawn(&c, "/usr/bin/true", 0, 0, v, 0)) bad |= 16;
  mach_port_t t; if (!task_for_pid(mach_task_self(), pid, &t) || !kill(pid, 0)) bad |= 32;
  if (getenv("HOME") || getenv("PATH")) bad |= 64;
  for (int i = 4; i < 256; i++) if (fcntl(i, F_GETFD) >= 0 && fcntl(i, F_GETPATH, b) >= 0 && !strncmp(b, "/Users", 6)) bad |= 128;
  return bad;
}

/* macOS checks the signatures of its video encoders when they're first listed, through a service that can reach the internet.
   Listing them before the sandbox closes means that service never has to be let in. No video has been seen yet. */
static void load_encoders(void) { CFArrayRef a = 0; if (!VTCopyVideoEncoderList(0, &a) && a) CFRelease(a); }
int main(int argc, char **argv) {
  struct rlimit none = {0, 0}; setrlimit(RLIMIT_CORE, &none); setrlimit(RLIMIT_FSIZE, &none);
  mach_port_array_t ports; mach_msg_type_number_t n = 0; if (!mach_ports_lookup(mach_task_self(), &ports, &n) && n > 1) {
    app = ports[0]; mach_vm_address_t a = 0; if (!mach_vm_map(mach_task_self(), &a, W_SHARED, 0, VM_FLAGS_ANYWHERE, ports[1], 0, FALSE, VM_PROT_READ | VM_PROT_WRITE, VM_PROT_READ | VM_PROT_WRITE, VM_INHERIT_NONE)) shared = (void *)a;
  }
  if (!shared) return 78;
  CFBundleGetMainBundle();   /* the picture system asks for this and crashes without it; its folder can't be read later */
  if (argc > 1) load_encoders();
  char *err = 0; if (sandbox_init_with_parameters(PROFILE, 0, (const char *const[]){0}, &err)) { fprintf(stderr, "%s\n", err ? err : "no sandbox"); return 77; }   /* never works without it */
  cm_quiet(); static cm_info info;
  for (;;) {
    w_msg m; w_args a; int src = -1;
    union { struct cmsghdr h; char b[CMSG_SPACE(sizeof(int))]; } c; struct iovec v = {&m, sizeof m}; struct msghdr mh = {.msg_iov = &v, .msg_iovlen = 1, .msg_control = &c, .msg_controllen = sizeof c};
    ssize_t r; do r = recvmsg(S, &mh, 0); while (r < 0 && errno == EINTR); if (r <= 0) return 0;
    struct cmsghdr *h = CMSG_FIRSTHDR(&mh); if (h && h->cmsg_type == SCM_RIGHTS) memcpy(&src, CMSG_DATA(h), sizeof src);
    if (r < (ssize_t)sizeof m) get((char *)&m + r, sizeof m - r); if (m.kind != W_CALL || m.len < sizeof a) return 1;
    get(&a, sizeof a); size_t more = m.len - sizeof a; char *x = more ? malloc(more + 1) : 0; if (more) { get(x, more); x[more] = 0; }
    drop(); if (!dec && m.op >= OP_SEEK_TO && m.op <= OP_CAPTION) return 1;
    cm_src in = {src, a.name, 0}; if ((m.op == OP_PROBE || m.op == OP_IMPORT) && a.i[7]) in.io = io(2); cm_buf out = {0};
    switch (m.op) {
      case OP_PROBE: done_info(cm_probe(in, &info), &info); break;
      case OP_IMPORT: { refused = filled = 0; int e = cm_import(in, io(0), io(1), a.i[0], &info); if (flush() && e >= 0) e = AVERROR(EIO); done_info(e, &info); break; }   /* follows OP_PROBE in the same reader */
      case OP_VERIFY: { cm_info i = {.container = a.i[1], .ntracks = (int)(more / sizeof(cm_track)), .tracks = (void *)x}; done(cm_verify(io(0), a.i[0], &i)); break; }
      case OP_OPEN: { cm_dec_close(dec); dec = 0; int e = cm_dec_open(io(0), a.i[0], a.i[1], &dec); if (e < 0) { done(e); break; }
        const char *st = a.i[0] == CM_SUBTITLE ? cm_dec_styles(dec) : 0; w_opened o = {cm_dec_aspect(dec), cm_dec_rotation(dec)}; done3(0, &o, sizeof o, st, st ? strlen(st) : 0, 0, 0); break; }
      case OP_SEEK_TO: done(cm_dec_seek(dec, a.d[0])); break;
      case OP_PICTURE: picture(); break;
      case OP_SOUND: { int e = cm_dec_sound(dec, &snd); w_sound w = {snd.frames, snd.channels, snd.rate, snd.mask, snd.pts}; if (e) done(e); else done3(0, &w, sizeof w, snd.data, (size_t)snd.frames * snd.channels * 4, 0, 0); break; }
      case OP_CAPTION: caption(); break;
      case OP_CLOSE: cm_dec_close(dec); dec = 0; done(0); break;
      case OP_INFO: { w_streams s = {0}; cm_out_track t[32]; memset(t, 0, sizeof t); int e = cm_out_info(io(0), s.video, &s.level, t, 32, &s.n); done3(e, &s, sizeof s, t, s.n * sizeof *t, 0, 0); break; }
      case OP_COPY: { int e = cm_out_copy(io(0), a.i[0], a.i[1], a.i[2], a.d[0], a.d[1], &out); done3(e, out.data, out.size, 0, 0, 0, 0); break; }
      case OP_VIDEO: { int e = cm_out_video(io(0), a.i[0], a.d[0], a.d[1], a.i[1], a.i[2], a.l[0], a.d[2], a.i[3], a.i[4], &out); done3(e, out.data, out.size, 0, 0, 0, 0); break; }
      case OP_AUDIO: { int e = cm_out_audio(io(0), a.i[0], a.i[1], a.i[2], a.i[3], a.i[4], a.l[0], a.l[1], &out); done3(e, out.data, out.size, 0, 0, 0, 0); break; }
      case OP_SELFTEST: done(selftest(x ? x : "", a.i[0])); break;
      default: return 1;
    }
    cm_buf_free(&out); free(x); if (src >= 0) close(src);
  }
}
