"""Local server for E5 Conveyor Robot.

    cd livecua && python robot/server.py [--port 8765]
    open http://127.0.0.1:8765/?physics=python#robot

Binds 127.0.0.1 only. Serves the livecua directory statically, plus
GET /robot/api/health and the WebSocket /robot/ws (same-origin only).
Each WebSocket owns one MuJoCo simulation that runs in real time until the
round ends; it is freed when the socket closes.
"""
from __future__ import annotations

import argparse
import asyncio
import json
import os
import sys
import time

from aiohttp import WSMsgType, web

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import mujoco  # noqa: E402
import sim  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MAX_SESSIONS = 2
SESSIONS = 0
STATE_HZ = 30


def allowed_hosts(port):
    return {f'127.0.0.1:{port}', f'localhost:{port}'}


@web.middleware
async def guard(request, handler):
    port = request.app['port']
    if request.host not in allowed_hosts(port):          # DNS rebinding
        return web.Response(status=403, text='forbidden host')
    if any(part.startswith('.') for part in request.path.split('/')):
        return web.Response(status=404)
    if request.path.startswith('/robot/api') or request.path.startswith('/robot/ws'):
        origin = request.headers.get('Origin')
        origins = {'http://' + h for h in allowed_hosts(port)}
        site = request.headers.get('Sec-Fetch-Site')
        if origin is not None and (origin not in origins or origin != 'http://' + request.host):
            return web.Response(status=403, text='cross-origin')
        if origin is None and (request.path.startswith('/robot/ws') or site not in (None, 'same-origin', 'none')):
            return web.Response(status=403, text='cross-origin')
    resp = await handler(request)
    resp.headers['Cache-Control'] = 'no-store'
    resp.headers['X-Content-Type-Options'] = 'nosniff'
    return resp


async def health(request):
    return web.json_response(dict(ok=True, mujoco=mujoco.__version__, sessions=SESSIONS, max=MAX_SESSIONS))


async def index(request):
    return web.FileResponse(os.path.join(ROOT, 'index.html'))


async def ws_handler(request):
    global SESSIONS
    if SESSIONS >= MAX_SESSIONS:
        return web.Response(status=503, text='busy')
    ws = web.WebSocketResponse(heartbeat=10, max_msg_size=1 << 16)
    await ws.prepare(request)
    SESSIONS += 1
    game: sim.Game | None = None
    loop_task = None

    async def run():
        nonlocal game
        last = time.perf_counter()
        next_state = last
        acc = 0.0
        while not ws.closed and game is not None:
            await asyncio.sleep(1 / 120)
            now = time.perf_counter()
            acc = min(acc + now - last, 0.1)   # if the host stalls, slow down instead of jumping
            last = now
            tick = sim.DT * sim.CTRL_STEPS
            n = int(acc / tick)
            if n:
                game.advance(n * tick)
                acc -= n * tick
            if game.outbox:
                for ev in game.outbox:
                    await ws.send_json(dict(t='ev', ev=ev))
                game.outbox.clear()
            if now >= next_state:
                # Keep the 30 Hz cadence independent of event-loop scheduling jitter.
                next_state = max(next_state + 1 / STATE_HZ, now)
                await ws.send_json(dict(t='s', **game.state()))
            if game.done:
                await ws.send_json(dict(t='end', report=game.report, events=game.events))
                return

    async def guarded():
        try:
            await run()
        except (asyncio.CancelledError, ConnectionResetError):
            raise
        except Exception as e:  # report and close instead of silently stalling
            print('session error:', repr(e), file=sys.stderr, flush=True)
            if not ws.closed:
                await ws.send_json(dict(t='error', message=str(e)))
                await ws.close()

    try:
        async for msg in ws:
            if msg.type != WSMsgType.TEXT:
                continue
            try:
                data = json.loads(msg.data)
            except ValueError:
                continue
            if not isinstance(data, dict):
                continue
            kind = data.get('t')
            if kind == 'start' and game is None:
                try:
                    level, seed = int(data.get('level', 1)), int(data.get('seed', 0))
                except (TypeError, ValueError):
                    level, seed = 1, 0
                voice = data.get('voice') if isinstance(data.get('voice'), dict) else {}
                game = sim.Game(level, seed, voice)
                await ws.send_json(dict(t='init', engine='MuJoCo Python', version=mujoco.__version__, **game.init_info()))
                loop_task = asyncio.create_task(guarded())
            elif kind == 'in' and game is not None:
                game.set_input(data)
            elif kind == 'quit':
                break
    finally:
        if loop_task:
            loop_task.cancel()
            try:
                await loop_task
            except (asyncio.CancelledError, Exception):
                pass
        game = None
        SESSIONS -= 1
        await ws.close()
    return ws


def make_app(port):
    app = web.Application(middlewares=[guard])
    app['port'] = port
    app.router.add_get('/robot/api/health', health)
    app.router.add_get('/robot/ws', ws_handler)
    app.router.add_get('/', index)
    app.router.add_static('/', ROOT, show_index=False, follow_symlinks=False)
    return app


async def start(port):
    runner = web.AppRunner(make_app(port), access_log=None)
    await runner.setup()
    await web.TCPSite(runner, '127.0.0.1', port).start()
    return runner


def main():
    ap = argparse.ArgumentParser(description='E5 Conveyor Robot local server (127.0.0.1 only)')
    ap.add_argument('--port', type=int, default=8765)
    ap.add_argument('--open', action='store_true', help='Open the game in the default browser')
    args = ap.parse_args()

    async def serve():
        runner = await start(args.port)
        print(f'Conveyor Robot ready: http://127.0.0.1:{args.port}/?physics=python#robot  (MuJoCo {mujoco.__version__}, Ctrl+C to stop)', flush=True)
        try:
            if args.open:
                import webbrowser
                await asyncio.to_thread(webbrowser.open, f'http://127.0.0.1:{args.port}/?physics=python#robot')
            await asyncio.Event().wait()
        finally:
            await runner.cleanup()

    try:
        asyncio.run(serve())
    except KeyboardInterrupt:
        pass


if __name__ == '__main__':
    main()
