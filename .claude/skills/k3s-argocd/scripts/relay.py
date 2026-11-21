# Vidarebefordrar 10.42.0.1:3128 (klustrets nätverk) -> sessionens agent-proxy på 127.0.0.1
import asyncio, os, sys
UP = int(os.environ["HTTPS_PROXY"].rsplit(":",1)[1])
async def pipe(r, w):
    try:
        while (d := await r.read(65536)): w.write(d); await w.drain()
    finally: w.close()
async def handle(cr, cw):
    try: ur, uw = await asyncio.open_connection("127.0.0.1", UP)
    except Exception: cw.close(); return
    await asyncio.gather(pipe(cr, uw), pipe(ur, cw), return_exceptions=True)
async def main():
    s = await asyncio.start_server(handle, "10.42.0.1", 3128); print("relay ->", UP, flush=True)
    async with s: await s.serve_forever()
asyncio.run(main())
