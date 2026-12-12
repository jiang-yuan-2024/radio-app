#!/usr/bin/env python3
"""合并蜻蜓全量目录与 radio-browser 补充源，生成 stations.json。"""
import json, os, re, hashlib, unicodedata

BASE = os.path.dirname(os.path.abspath(__file__))
DATA = os.path.join(BASE, "data")


def norm(s):
    s = unicodedata.normalize("NFKC", s or "").lower()
    s = re.sub(r"[\s\-_·・|/\\()（）\[\]【】,，.。、]+", "", s)
    return s.replace("fm", "").replace("广播", "").replace("电台", "").replace("之声", "").strip()


def main():
    qtfm = json.load(open(os.path.join(DATA, "qtfm.json")))
    out = []
    for s in qtfm:
        cid = s["id"]
        # 主源 + 备用源：同内容不同域名，代理层按顺序重试
        ups = [
            f"https://lhttp.qtfm.cn/live/{cid}/64k.mp3",
            f"http://lhttp.qingting.fm/live/{cid}/64k.mp3",
        ]
        out.append({
            "id": f"qt{cid}",
            "name": s["name"],
            "cats": s["cats"],
            "cover": s["cover"],
            "desc": s["desc"],
            "src": "qtfm",
            "ups": ups,
            "hls": f"https://ls-hw.qtfm.cn/live/{cid}/64k.m3u8",
        })

    # radio-browser 补充（跳过与蜻蜓重名的）
    qnames = {norm(s["name"]) for s in qtfm}
    rb_path = "/tmp/rb_keep.json"
    rb_added = 0
    if os.path.exists(rb_path):
        for s in json.load(open(rb_path)):
            n = (s.get("name") or "").strip()
            u = (s.get("url") or "").strip()
            if not n or not u:
                continue
            if norm(n) in qnames:
                continue
            qnames.add(norm(n))
            sid = "rb" + hashlib.md5(u.encode()).hexdigest()[:8]
            item = {
                "id": sid,
                "name": n,
                "cats": ["网络"],
                "cover": "",
                "desc": (s.get("tag") or "").replace(",", " · ")[:120],
                "src": "rb",
                "ups": [u],
            }
            if ".m3u8" in u:
                item["hls"] = u  # HLS 走浏览器端 hls.js，不经代理
                item["ups"] = []
            out.append(item)
            rb_added += 1

    # 分类统计
    from collections import Counter
    c = Counter()
    for s in out:
        for k in s["cats"]:
            c[k] += 1

    json.dump(out, open(os.path.join(DATA, "stations.json"), "w"), ensure_ascii=False)
    print(f"总计 {len(out)} 个电台（蜻蜓 {len(qtfm)} + 网络 {rb_added}）")
    for k, v in c.most_common():
        print(f"  {k:<6} {v}")
    print("有台标:", sum(1 for s in out if s["cover"]))
    print("HLS 直连:", sum(1 for s in out if s.get("hls")))


if __name__ == "__main__":
    main()
