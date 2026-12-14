#!/usr/bin/env python3
"""收音机 App 的本地服务：静态文件 + 电台数据 + 音频流代理。

为什么需要代理：
  1. 蜻蜓流不返回 CORS 头，浏览器里拿不到频谱数据；同源代理后可做可视化。
  2. 蜻蜓按 IP 限流，代理层可以按顺序重试备用域名，播放不断。
  3. radio-browser 的 HLS 台跨域无法直接播放，重写 m3u8 走代理即可。
"""
import json
import os
import socket
import sys
import threading
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

BASE = os.environ.get("RADIO_BASE") or os.path.dirname(os.path.abspath(__file__))
STATIC = os.path.join(BASE, "static")
DATA = os.path.join(BASE, "data")
# 安卓上 APK 内的 python 目录升级会被替换，收藏/音量放到应用私有目录
STATE_DIR = os.environ.get("RADIO_STATE_DIR") or DATA
PORT = int(os.environ.get("RADIO_PORT", "8765"))

UA = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120 Safari/537.36"

MIME = {
    ".html": "text/html; charset=utf-8",
    ".css": "text/css; charset=utf-8",
    ".js": "application/javascript; charset=utf-8",
    ".json": "application/json; charset=utf-8",
    ".svg": "image/svg+xml",
    ".png": "image/png",
    ".woff2": "font/woff2",
}

_stations = None
_stations_lock = threading.Lock()


def stations():
    global _stations
    if _stations is None:
        with _stations_lock:
            if _stations is None:
                with open(os.path.join(DATA, "stations.json"), encoding="utf-8") as f:
                    _stations = json.load(f)
    return _stations


OFFICIAL_PATH = os.path.join(DATA, "official.json")
_official = None
_view = None


def official():
    """各台官方的直连流（电台自家 / 省台融媒体 / 阿基米德 / 喜马拉雅等），
    已实测可播。播放时优先走这些，失败再回落到蜻蜓。"""
    global _official
    if _official is None:
        try:
            with open(OFFICIAL_PATH, encoding="utf-8") as f:
                _official = json.load(f)
        except Exception:
            _official = {}
    return _official


def stations_view():
    global _view
    if _view is None:
        off = official()
        _view = [dict(s, off=off[s["id"]]) if s["id"] in off else s for s in stations()]
    return _view


STATE_PATH = os.path.join(STATE_DIR, "state.json")
_state_lock = threading.Lock()


def load_state():
    try:
        with open(STATE_PATH, encoding="utf-8") as f:
            return json.load(f)
    except Exception:
        return {"favorites": [], "history": [], "volume": 0.8, "lastId": None}


def save_state(st):
    tmp = STATE_PATH + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(st, f, ensure_ascii=False)
    os.replace(tmp, STATE_PATH)


def fetch(url, timeout=9, extra=None):
    h = {"User-Agent": UA, "Accept": "*/*", "Connection": "close"}
    if extra:
        h.update(extra)
    req = urllib.request.Request(url, headers=h)
    return urllib.request.urlopen(req, timeout=timeout)


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"
    server_version = "RadioApp/1.0"

    def log_message(self, fmt, *args):
        if os.environ.get("RADIO_VERBOSE"):
            sys.stderr.write("%s - %s\n" % (self.address_string(), fmt % args))

    # ---------- 基础响应 ----------
    def _send(self, code, body=b"", ctype="text/plain; charset=utf-8", extra=None):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Access-Control-Allow-Origin", "*")
        if extra:
            for k, v in extra.items():
                self.send_header(k, v)
        self.end_headers()
        if body:
            self.wfile.write(body)

    def _json(self, obj, code=200):
        self._send(code, json.dumps(obj, ensure_ascii=False).encode(), "application/json; charset=utf-8")

    # ---------- 路由 ----------
    def do_OPTIONS(self):
        self.send_response(204)
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Headers", "*")
        self.end_headers()

    def do_GET(self):
        u = urllib.parse.urlparse(self.path)
        path, qs = u.path, urllib.parse.parse_qs(u.query)

        if path == "/api/stations":
            return self._json(stations_view())
        if path == "/api/state":
            return self._json(load_state())
        if path == "/api/ping":
            return self._json({"ok": True, "count": len(stations())})
        if path == "/stream":
            return self.stream_proxy(qs.get("id", [""])[0], qs.get("u", [""])[0])
        if path == "/hls":
            return self.hls_proxy(qs.get("id", [""])[0], qs.get("u", [""])[0])
        if path == "/" or path == "":
            return self._serve_file("index.html")
        return self._serve_file(path.lstrip("/"))

    def do_POST(self):
        u = urllib.parse.urlparse(self.path)
        if u.path != "/api/state":
            return self._json({"error": "not found"}, 404)
        try:
            n = int(self.headers.get("Content-Length") or 0)
            st = json.loads(self.rfile.read(n) or b"{}")
        except Exception:
            return self._json({"error": "bad json"}, 400)
        if not isinstance(st, dict):
            return self._json({"error": "bad payload"}, 400)
        with _state_lock:
            cur = load_state()
            cur.update(st)
            save_state(cur)
        return self._json({"ok": True})

    # ---------- 静态文件 ----------
    def _serve_file(self, rel):
        rel = urllib.parse.unquote(rel)
        full = os.path.normpath(os.path.join(STATIC, rel))
        if not full.startswith(STATIC) or not os.path.isfile(full):
            return self._send(404, b"Not found")
        ext = os.path.splitext(full)[1].lower()
        try:
            with open(full, "rb") as f:
                body = f.read()
        except OSError:
            return self._send(500, b"Read error")
        cache = "no-cache" if ext in (".html", ".js", ".css") else "max-age=86400"
        self._send(200, body, MIME.get(ext, "application/octet-stream"), {"Cache-Control": cache})

    # ---------- 音频代理 ----------
    def stream_proxy(self, sid, direct=""):
        try:
            self._stream_proxy(sid, direct)
        except Exception:
            import traceback
            traceback.print_exc()

    def _stream_proxy(self, sid, direct=""):
        st = next((s for s in stations() if s["id"] == sid), None)
        # 自定义电台不在 stations.json 里，只有前端传来的 direct 地址
        if not st and not direct:
            return self._send(404, b"no such station")
        ups = list((st or {}).get("ups") or [])
        if direct:
            ups = [direct] + [u for u in ups if u != direct]
        if not ups:
            return self._send(502, b"no upstream")

        upstream = None
        first = b""
        for url in ups:
            try:
                r = fetch(url, timeout=7)
                if r.status not in (200, 206):
                    r.close()
                    continue
                # 先确认真的有数据再回 200，避免上游只握手不推流时客户端空转
                chunk = r.read(4096)
                if not chunk:
                    r.close()
                    continue
                upstream, first = r, chunk
                break
            except Exception:
                upstream = None
        if upstream is None:
            return self._send(502, b"upstream unavailable")

        self.send_response(200)
        self.send_header("Content-Type", "audio/mpeg")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Connection", "close")
        self.end_headers()
        try:
            self.wfile.write(first)
            self.wfile.flush()
            while True:
                chunk = upstream.read(8192)
                if not chunk:
                    break
                self.wfile.write(chunk)
                self.wfile.flush()
        except Exception:
            pass
        finally:
            try:
                upstream.close()
            except Exception:
                pass

    def hls_proxy(self, sid, target):
        st = next((s for s in stations() if s["id"] == sid), None)
        url = target or (st or {}).get("hls")
        if not url:
            return self._send(404, b"no hls source")

        try:
            r = fetch(url, timeout=10)
            body = r.read()
            base = url
            ctype = r.headers.get("Content-Type", "")
        except Exception:
            return self._send(502, b"hls upstream failed")

        if "mpegurl" in ctype.lower() or url.split("?")[0].endswith(".m3u8") or body[:7] == b"#EXTM3U":
            text = body.decode("utf-8", "replace")
            out = []
            for line in text.splitlines():
                s = line.strip()
                if not s:
                    continue
                if s.startswith("#"):
                    # 重写 URI="..." 属性（密钥、初始化片段等）
                    if 'URI="' in s:
                        pre, rest = s.split('URI="', 1)
                        inner, post = rest.split('"', 1)
                        absu = urllib.parse.urljoin(base, inner)
                        s = pre + 'URI="/hls?id=%s&u=%s"' % (
                            urllib.parse.quote(sid), urllib.parse.quote(absu, safe="")) + post
                    out.append(s)
                else:
                    absu = urllib.parse.urljoin(base, s)
                    out.append("/hls?id=%s&u=%s" % (urllib.parse.quote(sid), urllib.parse.quote(absu, safe="")))
            return self._send(200, ("\n".join(out) + "\n").encode(), "application/vnd.apple.mpegurl")
        return self._send(200, body, ctype or "application/octet-stream")


def pick_port(start):
    for p in range(start, start + 20):
        with socket.socket() as s:
            try:
                # 允许复用 TIME_WAIT 端口，否则重启服务会跳到新端口，
                # 而已经打开的窗口还停在旧地址上
                s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
                s.bind(("127.0.0.1", p))
                return p
            except OSError:
                continue
    raise SystemExit("no free port")


def start_server(start=None):
    """建好监听但不起循环，方便安卓端把 serve_forever 丢到后台线程。"""
    global PORT
    if start:
        PORT = int(start)
    PORT = pick_port(PORT)
    srv = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    srv.daemon_threads = True
    return srv, PORT


def main():
    srv, port = start_server()
    print(json.dumps({"port": port, "count": len(stations())}), flush=True)
    srv.serve_forever()


if __name__ == "__main__":
    main()
