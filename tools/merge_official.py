#!/usr/bin/env python3
"""把公开电台清单里的直连地址并入 data/official.json。

流程：候选清单 → 台名严格匹配 → 去重（跳过已有源）→ 逐条测活 → 只追加不覆盖。

候选清单格式（JSON 数组）：
    [{"n": "北京城市广播", "u": "https://.../playlist.m3u8"}, ...]

用法：
    python3 tools/merge_official.py candidates.json [--dry-run] [--max-per 3]

台名匹配只认归一化后的严格相等（剥掉「央广·」「CNR-10」这类前缀与频率后缀），
不做子串模糊匹配 —— 宁可漏掉，也不能把安徽交通的流挂到安徽综合上。
"""
import argparse
import collections
import json
import os
import random
import re
import ssl
import sys
import time
import unicodedata
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OFFICIAL = os.path.join(ROOT, "data", "official.json")
STATIONS = os.path.join(ROOT, "data", "stations.json")

UA = ("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
      "(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36")
CTX = ssl.create_default_context()
CTX.check_hostname = False
CTX.verify_mode = ssl.CERT_NONE

PREFIX = ["中央人民广播电台", "中国国际广播电台", "央广", "国广",
          "CNR", "CRI", "CGTN", "中央电台", "国际台"]


# ---------------- 台名归一化 ----------------
def _norm(s):
    s = unicodedata.normalize("NFKC", s or "").lower()
    s = re.sub(r"[\s\u00b7\-—_·、,，.。:：()（）\[\]【】《》\"'`~!！?？/\\|+*&^%$#@=]", "", s)
    s = re.sub(r"(fm|am|调频)?\d+(\.\d+)?$", "", s)
    return s


def name_keys(s):
    """完整键 + 剥前缀键 + 去掉 CNR-10 序号后的键"""
    n = _norm(s)
    base = {n, re.sub(r"^(cnr|cri)\d+", "", n)}
    out = []
    for b in base:
        out.append(b)
        for p in PREFIX:
            pn = _norm(p)
            if b.startswith(pn) and len(b) > len(pn) + 1:
                out.append(b[len(pn):])
    out += [re.sub(r"^\d+", "", k) for k in out]
    return [k for k in dict.fromkeys(out) if k]


def hostpath(u):
    p = urllib.parse.urlparse(u if "//" in u else "http://" + u)
    h = (p.hostname or "").lower()
    h = h.replace("lhttp-hw.qtfm.cn", "lhttp.qtfm.cn").replace("lhttp.qingting.fm", "lhttp.qtfm.cn")
    return h + re.sub(r"/+$", "", p.path or "")


def tier(u):
    """数值越小越优先：自有域名 → 喜马 → 蜻蜓"""
    h = (urllib.parse.urlparse(u).hostname or "").lower()
    if "qtfm" in h or "qingting" in h:
        return 3
    if "xmcdn" in h or "ximalaya" in h:
        return 2
    return 1


# ---------------- 测活 ----------------
def _get(url, nbytes=None, timeout=9):
    h = {"User-Agent": UA, "Accept": "*/*"}
    if nbytes:
        h["Range"] = "bytes=0-%d" % (nbytes - 1)
    r = urllib.request.urlopen(urllib.request.Request(url, headers=h),
                               timeout=timeout, context=CTX)
    return r.status, r.headers.get("Content-Type", ""), r.read(nbytes or 4096), r.geturl()


def probe_audio(u):
    try:
        st, ct, data, _ = _get(u, 2048)
        if st not in (200, 206) or len(data) < 256:
            return "fail", "http %s len %d" % (st, len(data))
        if data[:16].lower().lstrip().startswith((b"<html", b"<!doc")):
            return "fail", "html page"
        return "ok", "%s %s" % (st, ct.split(";")[0])
    except Exception as e:
        return "fail", type(e).__name__


def probe_hls(u):
    try:
        st, ct, data, final = _get(u, 8192)
        if st not in (200, 206):
            return "fail", "http %s" % st
        txt = data.decode("utf-8", "replace")
        if "#EXTM3U" not in txt:
            return "fail", "not m3u8"

        def first_uri(body, base):
            for line in body.splitlines():
                line = line.strip()
                if line and not line.startswith("#"):
                    return urllib.parse.urljoin(base, line)
            return None

        seg = first_uri(txt, final)
        if not seg:
            return "fail", "empty playlist"
        if seg.split("?")[0].endswith(".m3u8"):  # master → 取变体
            st2, _, d2, f2 = _get(seg, 2048)
            if st2 not in (200, 206):
                return "fail", "variant http %s" % st2
            t2 = d2.decode("utf-8", "replace")
            if "#EXTM3U" not in t2:
                return "fail", "variant not m3u8"
            seg = first_uri(t2, f2)
            if not seg:
                return "fail", "variant empty"
        st3, _, d3, _ = _get(seg, 1500)
        if st3 not in (200, 206) or len(d3) < 200:
            return "fail", "segment %s %dB" % (st3, len(d3))
        return "ok", "hls %dB" % len(d3)
    except Exception as e:
        return "fail", type(e).__name__


def probe(item):
    kind = "hls" if ".m3u8" in item["u"] else "audio"
    res, note = (probe_hls if kind == "hls" else probe_audio)(item["u"])
    return dict(item, kind=kind, status=res, note=note)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("candidates", help="候选清单 JSON")
    ap.add_argument("--dry-run", action="store_true", help="只匹配不写入")
    ap.add_argument("--max-per", type=int, default=3, help="每台最多保留几条直连源")
    args = ap.parse_args()

    proj = json.load(open(STATIONS, encoding="utf-8"))
    off = json.load(open(OFFICIAL, encoding="utf-8"))
    cand = json.load(open(args.candidates, encoding="utf-8"))

    idx = collections.defaultdict(list)
    for s in proj:
        for k in name_keys(s["name"]):
            idx[k].append(s)

    existing = {}
    for s in proj:
        S = {hostpath(u) for u in (s.get("ups") or [])}
        if s.get("hls"):
            S.add(hostpath(s["hls"]))
        S |= {hostpath(o["u"]) for o in off.get(s["id"], [])}
        existing[s["id"]] = S

    picked, seen = [], set()
    for c in cand:
        tgt = None
        for k in name_keys(c["n"]):
            if k in idx:
                ids = {x["id"] for x in idx[k]}
                if len(ids) == 1:      # 歧义就跳过
                    tgt = idx[k][0]
                break
        if not tgt:
            continue
        key = (tgt["id"], hostpath(c["u"]))
        if key in seen or key[1] in existing[tgt["id"]]:
            continue
        seen.add(key)
        picked.append({"id": tgt["id"], "name": tgt["name"], "u": c["u"]})

    print("匹配到 %d 条新源，覆盖 %d 台" % (len(picked), len({p['id'] for p in picked})))
    if not picked:
        return

    print("测活中（HLS 会验到首个分片）…")
    out = []
    slow = [p for p in picked if tier(p["u"]) == 3]
    fast = [p for p in picked if tier(p["u"]) != 3]

    def run_fast():
        with ThreadPoolExecutor(max_workers=5) as ex:
            futs = []
            for p in fast:
                futs.append(ex.submit(probe, p))
                time.sleep(random.uniform(0.15, 0.35))
            for f in futs:
                out.append(f.result())

    run_fast()
    for p in slow:                      # 蜻蜓节流，慢一点
        out.append(probe(p))
        time.sleep(random.uniform(1.2, 1.8))

    ok = [x for x in out if x["status"] == "ok"]
    print("通过 %d / %d" % (len(ok), len(out)))
    if args.dry_run:
        for x in ok[:20]:
            print("  ", x["name"], x["u"][:70])
        return

    added = 0
    for sid, items in _by_id(ok).items():
        cur = off.get(sid, [])
        room = args.max_per - len(cur)
        if room <= 0:
            continue
        have = {hostpath(o["u"]) for o in cur}
        for x in sorted(items, key=lambda o: tier(o["u"]))[:room]:
            if hostpath(x["u"]) in have:
                continue
            cur.append({"u": x["u"], "kind": x["kind"]})
            added += 1
        off[sid] = cur

    json.dump(off, open(OFFICIAL, "w", encoding="utf-8"),
              ensure_ascii=False, indent=1, sort_keys=True)
    print("写入 %d 条，official.json 现有 %d 台 / %d 条源"
          % (added, len(off), sum(len(v) for v in off.values())))


def _by_id(items):
    d = collections.defaultdict(list)
    for x in items:
        d[x["id"]].append(x)
    return d


if __name__ == "__main__":
    main()
