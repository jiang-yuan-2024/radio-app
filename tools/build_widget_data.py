#!/usr/bin/env python3
"""把电台数据打包成桌面小部件可直接 import 的 JS 文件。

小部件离线自播时不经过 server.py，必须自带一份电台表。为了减小体积，
用紧凑数组而不是对象输出：[id, name, cats, cover, hls, ups, off]，
其中 off 是 [[kind, url], ...]，由 data/official.json 按 id 合并进来。

用法：
    python3 tools/build_widget_data.py
"""
import json
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DATA = os.path.join(ROOT, "data")
OUT = os.path.join(
    ROOT, "desktop-widget", "com.github.jiang.radio-widget",
    "contents", "ui", "stations-data.js",
)


def main():
    with open(os.path.join(DATA, "stations.json"), encoding="utf-8") as f:
        stations = json.load(f)
    official_path = os.path.join(DATA, "official.json")
    official = {}
    if os.path.exists(official_path):
        with open(official_path, encoding="utf-8") as f:
            official = json.load(f)

    rows = []
    seen = set()
    for s in stations:
        sid = s.get("id")
        if not sid or sid in seen:
            continue
        seen.add(sid)
        offs = []
        for it in official.get(sid, []):
            u = it.get("u")
            if u:
                offs.append([it.get("kind") or "audio", u])
        rows.append([
            sid,
            s.get("name", ""),
            s.get("cats") or [],
            s.get("cover", ""),
            s.get("hls") or "",
            s.get("ups") or [],
            offs,
        ])

    body = ",\n".join(json.dumps(r, ensure_ascii=False, separators=(",", ":")) for r in rows)
    text = (
        ".pragma library\n"
        "// 自动生成，勿手改：python3 tools/build_widget_data.py\n"
        "// 数据来源 data/stations.json + data/official.json\n"
        "var STATIONS = [\n" + body + "\n];\n"
    )
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "w", encoding="utf-8") as f:
        f.write(text)
    print("wrote %s: %d stations, %d bytes" % (OUT, len(rows), len(text.encode("utf-8"))))


if __name__ == "__main__":
    main()
