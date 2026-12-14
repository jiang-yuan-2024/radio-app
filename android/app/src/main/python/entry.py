"""安卓端入口：由 Kotlin 通过 Chaquopy 调用 start(files_dir)。

做的事很少——设好目录、起 HTTP 服务的后台线程、把端口号回给 Java。
代理、HLS 重写、多源回退这些逻辑原样复用桌面版的 server.py。
"""
import os
import sys
import threading

_HERE = os.path.dirname(os.path.abspath(__file__))

_server = None
_port = 0


def start(files_dir):
    global _server, _port
    if _server is not None:
        return _port

    os.environ["RADIO_BASE"] = _HERE
    os.environ["RADIO_STATE_DIR"] = files_dir
    if _HERE not in sys.path:
        sys.path.insert(0, _HERE)

    import server

    _server, _port = server.start_server()
    threading.Thread(
        target=_server.serve_forever, name="radio-http", daemon=True
    ).start()
    print("[radio] listening on http://127.0.0.1:%d/" % _port, flush=True)
    return _port
