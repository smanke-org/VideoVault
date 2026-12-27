#!/usr/bin/env python3
"""A slow connection for tests: slow-net.py <listen> <target> <kbps> <round trip ms> [<down from s>-<to s>], on this Mac only."""
import asyncio, sys, time
listen, target, kbps, rtt = map(int, sys.argv[1:5])
gap = tuple(map(float, sys.argv[5].split("-"))) if len(sys.argv) > 5 else None
first = None; free = 0.0
def down(): return gap and first and gap[0] <= time.time() - first < gap[1]
async def pump(r, w, slow):
    global free
    q = asyncio.Queue(64)
    async def out():
        while True:
            at, d = await q.get()
            await asyncio.sleep(max(0, at - time.time()))
            if d is None: break
            while down(): await asyncio.sleep(0.2)
            w.write(d); await w.drain()
        w.close()
    t = asyncio.create_task(out())
    try:
        while d := await r.read(8192):
            now = time.time()
            if slow:   # every connection shares the one line
                free = max(free, now) + len(d) * 8 / kbps / 1000; await asyncio.sleep(max(0, free - now))
            await q.put((time.time() + rtt / 2000, d))
    except OSError: pass
    await q.put((0, None))
    try: await t
    except OSError: pass
async def met(r, w):
    global first
    first = first or time.time()
    if down(): await asyncio.sleep(30); w.close(); return
    try: a, b = await asyncio.open_connection("127.0.0.1", target)
    except OSError: w.close(); return
    await asyncio.gather(pump(r, b, False), pump(a, w, True))
async def main():
    async with await asyncio.start_server(met, "127.0.0.1", listen) as s: await s.serve_forever()
asyncio.run(main())
