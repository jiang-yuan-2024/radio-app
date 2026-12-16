#!/usr/bin/python3
"""桌面小部件与主程序共享状态的桥接脚本（仅标准库）。

小部件离线自播时没有 server.py 可调用，直接由这个小脚本读写主程序的
data/state.json，保证收藏、最近播放、上次收听的电台在主程序打开后能接上。

用法：
  radio-bridge.py read          输出当前状态 JSON
  radio-bridge.py play <id>     设为最近播放并置顶历史，输出更新后的状态
  radio-bridge.py fav <id>      切换收藏，输出更新后的状态
"""
import fcntl
import json
import os
import sys

DEFAULT = {
    "favorites": [],
    "history": [],
    "volume": 0.8,
    "lastId": None,
    "custom": [],
    "hidden": [],
}


def state_candidates():
    env = os.environ.get("RADIO_STATE_FILE")
    if env:
        return [env]
    home = os.path.expanduser("~")
    return [
        "/home/jiang/WorkBuddy/2026-12-11-02-00-54/radio-app/data/state.json",
        os.path.join(home, "radio-app", "data", "state.json"),
        os.path.join(home, ".local", "share", "radio-app", "state.json"),
    ]


def resolve_state():
    for p in state_candidates():
        if os.path.exists(p):
            return p
    return state_candidates()[0]


def normalize(st):
    if not isinstance(st, dict):
        st = {}
    out = dict(DEFAULT)
    out.update(st)
    for k in ("favorites", "history", "custom", "hidden"):
        if not isinstance(out.get(k), list):
            out[k] = []
    try:
        v = float(out.get("volume", 0.8))
    except (TypeError, ValueError):
        v = 0.8
    out["volume"] = max(0.0, min(1.0, v))
    if not isinstance(out.get("lastId"), str) or not out["lastId"]:
        out["lastId"] = None
    return out


def load(path):
    try:
        with open(path, encoding="utf-8") as f:
            return normalize(json.load(f))
    except Exception:
        return normalize({})


def save(path, st):
    d = os.path.dirname(path)
    if d:
        os.makedirs(d, exist_ok=True)
    tmp = path + ".widget.tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(st, f, ensure_ascii=False)
    os.replace(tmp, path)


def mutate(path, fn):
    lock_path = path + ".lock"
    d = os.path.dirname(path)
    if d:
        os.makedirs(d, exist_ok=True)
    with open(lock_path, "w") as lf:
        fcntl.flock(lf, fcntl.LOCK_EX)
        st = load(path)
        fn(st)
        save(path, st)
        return st


def do_play(st, sid):
    hist = [x for x in st["history"] if x != sid]
    hist.insert(0, sid)
    st["history"] = hist[:40]
    st["lastId"] = sid


def do_fav(st, sid):
    favs = list(st["favorites"])
    if sid in favs:
        favs = [x for x in favs if x != sid]
    else:
        favs.append(sid)
    st["favorites"] = favs


def main():
    argv = sys.argv[1:]
    cmd = argv[0] if argv else "read"
    arg = argv[1] if len(argv) > 1 else ""
    path = resolve_state()

    if cmd == "read":
        print(json.dumps(load(path), ensure_ascii=False, separators=(",", ":")))
        return

    if cmd == "play":
        if not arg:
            sys.exit(2)
        apply = lambda st: do_play(st, arg)
    elif cmd == "fav":
        if not arg:
            sys.exit(2)
        apply = lambda st: do_fav(st, arg)
    else:
        sys.exit(2)

    try:
        st = mutate(path, apply)
    except Exception as e:  # 写失败也输出当前状态，别让小部件卡住
        sys.stderr.write("radio-bridge: %s\n" % e)
        print(json.dumps(load(path), ensure_ascii=False, separators=(",", ":")))
        return
    print(json.dumps(st, ensure_ascii=False, separators=(",", ":")))


if __name__ == "__main__":
    main()
