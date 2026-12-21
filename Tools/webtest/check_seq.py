"""Check that the web panel's diffs rebuild the full picture.

usage: python check_seq.py <seq.json from web_offline.lua>
seq.json = [full, diff, diff, ..., full].  Applies the diffs to the first full picture
the way app.js does and compares every widget with the last full picture.
"""
import json
import sys

FIELDS = ["name", "type", "x", "y", "w", "h", "z", "vis", "skin", "text", "angle", "en", "password", "wheel", "click"]


def widgets(full):
    return {a[0]: dict(zip(FIELDS, a)) for a in full["w"]}


def main(path):
    seq = json.load(open(path, encoding="utf-8"))
    first, diffs, last = seq[0], seq[1:-1], seq[-1]
    assert first["kind"] == "full" and last["kind"] == "full"
    model, skins = widgets(first), dict(first["skins"])
    changed = set()
    for d in diffs:
        assert d["kind"] == "diff", d["kind"]
        skins.update(d.get("skins") or {})
        for name, c in (d.get("w") or {}).items():
            w = model[name]
            changed.add(name)
            if "t" in c:
                w["text"] = c["t"]
            if "b" in c:
                w["x"], w["y"], w["w"], w["h"], w["z"], w["angle"] = c["b"]
            if "v" in c:
                w["vis"] = c["v"]
            if "s" in c:
                w["skin"] = c["s"]
            if "e" in c:
                w["en"] = c["e"]
    want = widgets(last)
    bad = 0
    for name, w in want.items():
        got = model[name]
        for f in ("x", "y", "w", "h", "z", "vis", "text", "angle", "en"):
            if got[f] != w[f] and not (name.startswith("ed") and f == "text"):
                bad += 1
                if bad <= 15:
                    print(f"  {name}.{f}: diffs gave {got[f]!r}, full picture has {w[f]!r}")
        # skin ids may differ between pictures only if the skin itself differs
        if skins.get(got["skin"]) != last["skins"].get(w["skin"]):
            bad += 1
            if bad <= 15:
                print(f"  {name}.skin: {skins.get(got['skin'])} vs {last['skins'].get(w['skin'])}")
    print(f"{len(diffs)} diffs, {len(changed)} widgets changed, {len(want)} widgets compared, {bad} mismatches")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
