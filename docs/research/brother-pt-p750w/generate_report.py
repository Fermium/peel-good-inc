"""Builds report.md from results/*.json and fields.yaml (Deep-Research-skills /research-report step).

Run: python generate_report.py  (needs PyYAML)
"""
import json
import re
from pathlib import Path

import yaml

HERE = Path(__file__).resolve().parent
fields = yaml.safe_load((HERE / "fields.yaml").read_text())["fields"]
outline = yaml.safe_load((HERE / "outline.yaml").read_text())
order = [i["name"] for i in outline["items"]]
results = {json.loads(p.read_text())["name"]: json.loads(p.read_text()) for p in sorted((HERE / "results").glob("*.json"))}
known = {f["name"] for cat in fields.values() for f in cat}


def anchor(name):
    return re.sub(r"[^a-z0-9 -]", "", name.lower()).replace(" ", "-")


def skip(item, key, value):
    if key in item.get("uncertain", []) or value in (None, ""):
        return True
    return isinstance(value, str) and "[uncertain]" in value and len(value.strip()) <= len("[uncertain]")


def fmt(value):
    if isinstance(value, list):
        return "<br>".join(f"<{v}>" if str(v).startswith("http") else str(v) for v in value)
    if isinstance(value, dict):
        return "; ".join(f"{k}: {fmt(v)}" for k, v in value.items())
    return str(value).replace("\n", "<br>")


lines = [f"# {outline['topic']}", "", f"Research date: {outline['date']}. Generated from `results/*.json` by `generate_report.py`.", "", "## Contents", ""]
for n, name in enumerate(order, 1):
    item = results[name]
    lines.append(f"{n}. [{name}](#{anchor(name)}) - {item['kind']} | {item['verdict']}")
lines.append("")
for name in order:
    item = results[name]
    lines += [f"## {name}", ""]
    for cat, flist in fields.items():
        rows = [(f["name"], item.get(f["name"])) for f in flist if not skip(item, f["name"], item.get(f["name"]))]
        rows = [r for r in rows if r[0] != "name"]
        if not rows:
            continue
        lines += [f"### {cat.replace('_', ' ').capitalize()}", "", "| Field | Value |", "|---|---|"]
        lines += [f"| {k.replace('_', ' ')} | {fmt(v).replace('|', '/')} |" for k, v in rows]
        lines.append("")
    extra = {k: v for k, v in item.items() if k not in known and k != "uncertain"}
    if extra:
        lines += ["### Other info", ""] + [f"- {k}: {fmt(v)}" for k, v in extra.items()] + [""]
    if item.get("uncertain"):
        lines += ["Uncertain (left out above):", ""] + [f"- {u}" for u in item["uncertain"]] + [""]
(HERE / "report.md").write_text("\n".join(lines))
print("wrote", HERE / "report.md")
