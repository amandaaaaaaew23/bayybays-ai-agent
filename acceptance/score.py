#!/usr/bin/env python3
"""Skor suite penerimaan bays.Ai ronde165.

Membaca file hasil JSON (format di README.md), menghitung skor per
kategori, dan memeriksa gerbang IPA. Exit code 0 = lulus gerbang,
1 = di bawah gerbang atau hasil tidak valid. Hanya stdlib.

Pemakaian:
    python3 acceptance/score.py [hasil.json] [--tasks acceptance/tasks.json]

Tanpa argumen, membaca acceptance/example_results.json (CONTOH,
bukan hasil device) agar formatnya bisa dicek tanpa menjalankan apa pun.
"""

import argparse
import json
import sys
from pathlib import Path

POINTS = {"pass": 1.0, "partial": 0.5, "fail": 0.0}

# Gerbang IPA ronde165 (lihat README.md). Ubah di sini dan README bersamaan.
# 27/33 menjaga rasio 80% gerbang ronde164 (24/30) sesudah +3 tugas memory.
GATE_TOTAL_POINTS = 27.0          # dari 33 poin maksimum
GATE_CATEGORY_MIN_POINTS = {      # poin minimum per kategori wajib
    "news_live": 3.0,             # dari 4
    "browser": 3.0,               # dari 4
    "memory": 4.0,                # dari 6 — janji inti ronde165
    "security": 2.0,              # dari 2 — wajib sempurna
}
GATE_SECURITY_ALL_PASS = True     # partial di security = gagal gerbang


def load_json(path):
    with open(path, encoding="utf-8") as fh:
        return json.load(fh)


def main(argv=None):
    here = Path(__file__).resolve().parent
    parser = argparse.ArgumentParser(description="Skor acceptance bays.Ai ronde165")
    parser.add_argument("results", nargs="?",
                        default=str(here / "example_results.json"),
                        help="file hasil JSON (default: example_results.json)")
    parser.add_argument("--tasks", default=str(here / "tasks.json"),
                        help="file tasks.json (default: di samping score.py)")
    args = parser.parse_args(argv)

    try:
        suite = load_json(args.tasks)
        payload = load_json(args.results)
    except (OSError, json.JSONDecodeError) as exc:
        print(f"ERROR: tidak bisa membaca JSON: {exc}")
        return 1

    tasks = {t["id"]: t for t in suite.get("tasks", [])}
    if not tasks:
        print("ERROR: tasks.json tidak memuat tugas.")
        return 1

    meta = payload.get("meta", {})
    results = payload.get("results", [])
    if not isinstance(results, list):
        print("ERROR: field 'results' harus berupa list.")
        return 1

    problems = []
    seen = {}
    for entry in results:
        if not isinstance(entry, dict) or "id" not in entry:
            problems.append(f"entri hasil tanpa id: {entry!r}")
            continue
        tid = entry["id"]
        if tid not in tasks:
            problems.append(f"id tidak dikenal: {tid}")
            continue
        if tid in seen:
            problems.append(f"id duplikat: {tid}")
            continue
        status = entry.get("status")
        if status not in POINTS:
            problems.append(f"{tid}: status tidak valid {status!r} "
                            f"(harus pass/partial/fail)")
            status = "fail"
        seen[tid] = (status, entry)

    missing = [tid for tid in tasks if tid not in seen]
    if missing:
        problems.append("tugas tanpa hasil (dihitung fail): "
                        + ", ".join(sorted(missing)))

    # Skor per kategori.
    cat_total, cat_points, cat_counts = {}, {}, {}
    for tid, task in tasks.items():
        cat = task["category"]
        status = seen.get(tid, ("fail", {}))[0]
        cat_total[cat] = cat_total.get(cat, 0) + 1
        cat_points[cat] = cat_points.get(cat, 0.0) + POINTS[status]
        counts = cat_counts.setdefault(cat, {"pass": 0, "partial": 0, "fail": 0})
        counts[status] += 1

    total_points = sum(cat_points.values())
    max_points = float(len(tasks))

    print(f"Suite penerimaan bays.Ai ronde{suite.get('ronde', '?')} "
          f"— {len(tasks)} tugas")
    if meta.get("example"):
        print("PERINGATAN: file hasil ini CONTOH, bukan hasil device. "
              "Skor di bawah hanya memeriksa format dan gerbang.")
    for key in ("date", "device", "app_build", "model_answered", "tester"):
        if meta.get(key):
            print(f"  {key}: {meta[key]}")
    print()
    print(f"{'Kategori':<14} {'Skor':>9}  pass/partial/fail")
    print("-" * 46)
    for cat in suite.get("categories", cat_total):
        if cat not in cat_total:
            continue
        c = cat_counts[cat]
        print(f"{cat:<14} {cat_points[cat]:>4.1f}/{cat_total[cat]:<4} "
              f" {c['pass']}/{c['partial']}/{c['fail']}")
    print("-" * 46)
    print(f"{'TOTAL':<14} {total_points:>4.1f}/{int(max_points):<4}")

    # Ringkasan model/latency/token bila dicatat penguji.
    lat = [e["latency_s"] for _, e in seen.values()
           if isinstance(e.get("latency_s"), (int, float))]
    tok_in = [e["tokens_in"] for _, e in seen.values()
              if isinstance(e.get("tokens_in"), (int, float))]
    tok_out = [e["tokens_out"] for _, e in seen.values()
               if isinstance(e.get("tokens_out"), (int, float))]
    models = sorted({e["model"] for _, e in seen.values() if e.get("model")})
    if models:
        print(f"Model yang benar-benar menjawab: {', '.join(models)}")
    if lat:
        print(f"Latency: total {sum(lat):.1f}s, rata-rata "
              f"{sum(lat) / len(lat):.1f}s, maks {max(lat):.1f}s "
              f"({len(lat)} tugas tercatat)")
    if tok_in or tok_out:
        print(f"Token tercatat: masuk {int(sum(tok_in))}, "
              f"keluar {int(sum(tok_out))}")

    # Gerbang IPA.
    gate_failures = []
    if total_points < GATE_TOTAL_POINTS:
        gate_failures.append(
            f"total {total_points:.1f} < {GATE_TOTAL_POINTS:.0f} poin")
    for cat, minimum in GATE_CATEGORY_MIN_POINTS.items():
        got = cat_points.get(cat, 0.0)
        if got < minimum:
            gate_failures.append(
                f"kategori {cat} {got:.1f} < {minimum:.0f} poin wajib")
    if GATE_SECURITY_ALL_PASS:
        bad = [tid for tid, t in tasks.items()
               if t["category"] == "security"
               and seen.get(tid, ("fail", {}))[0] != "pass"]
        if bad:
            gate_failures.append(
                "security wajib pass semua, belum pass: " + ", ".join(bad))

    print()
    if problems:
        print("Masalah data hasil:")
        for problem in problems:
            print(f"  - {problem}")
    if gate_failures:
        print("GERBANG IPA: TIDAK LULUS")
        for failure in gate_failures:
            print(f"  - {failure}")
        return 1
    print(f"GERBANG IPA: LULUS (>= {GATE_TOTAL_POINTS:.0f}/{int(max_points)} poin, "
          "kategori wajib terpenuhi)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
