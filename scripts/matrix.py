#!/usr/bin/env python3
"""Read matrix.json. Single access point for every script and workflow.

  matrix.py ids                     one target id per line
  matrix.py row <id>                one target as JSON
  matrix.py images                  {"images":[{"id":...,"image":...}]} (workflow outputs)
  matrix.py emit <id...>            {"include":[{"id":...,"image":...,"releaseLabel":...}]}
  matrix.py summary                 GitHub Actions job-summary markdown
  matrix.py check                   structural sanity; exit 1 with reasons

Path of truth: matrix.json at the repo root. Nothing else may hardcode a
kernel version, toolchain URL, checksum or vermagic.
"""
import json
import sys

SCHEMA_VERSION = 1


def load(path="matrix.json"):
    with open(path, encoding="utf-8") as fh:
        return json.load(fh)


def rows(matrix):
    return matrix.get("targets", [])


def find(matrix, tid):
    for row in rows(matrix):
        if row["id"] == tid:
            return row
    sys.exit("matrix: no such target id: %s" % tid)


def check(matrix):
    problems = []
    if matrix.get("schemaVersion") != SCHEMA_VERSION:
        problems.append("schemaVersion != %d" % SCHEMA_VERSION)
    seen = set()
    for row in rows(matrix):
        rid = row.get("id", "?")
        if rid in seen:
            problems.append("duplicate id: %s" % rid)
        seen.add(rid)
        for key in ("id", "arch", "kernelrelease", "status", "image", "firmware"):
            if key not in row:
                problems.append("%s: missing key %s" % (rid, key))
        for a in ("kernel", "toolchain"):
            art = row.get(a, {})
            if art.get("mode") == "none":
                continue
            if art.get("mode") not in ("tarball", "tarballs", "kernel-org", "apt"):
                problems.append("%s: %s.mode unknown: %r" % (rid, a, art.get("mode")))
            if art.get("mode") == "apt":
                if not art.get("packages"):
                    problems.append("%s: %s mode apt but packages empty" % (rid, a))
                continue
            urls = art.get("urls") or []
            parts = art.get("parts") or []
            if mode_is_stream(art) and not urls and not parts:
                problems.append("%s: %s has mode %s but no urls/parts" % (rid, a, art.get("mode")))
        if row.get("status") == "verified-on-device" and not row.get("vermagic"):
            problems.append("%s: verified-on-device but no vermagic pinned" % rid)
    return problems


def mode_is_stream(art):
    return art.get("mode") in ("tarball", "kernel-org") or bool(art.get("parts"))


def emit(matrix, ids):
    inc = []
    for tid in ids:
        row = find(matrix, tid)
        inc.append({"id": row["id"], "image": row["image"], "releaseLabel": row["releaseLabel"]})
    return {"include": inc}


def summary(matrix):
    out = ["## Target matrix", "",
           "| target | kernel | status | vermagic | toolchain | kernel source |",
           "| --- | --- | --- | --- | --- | --- |"]
    for row in rows(matrix):
        art = row.get("kernel", {})
        src = art.get("name") or (art.get("urls") or ["?"])[0].split("/")[-1]
        tc = row.get("toolchain", {})
        tcname = tc.get("name") or "(host gcc)"
        out.append("| `%s` | %s | %s | %s | %s | %s |" % (
            row["id"], row.get("kernelrelease"), row.get("status"),
            row.get("vermagic") or "_unpinned (actual recorded in build-info)_",
            tcname, src))
    out.append("")
    out.append("`built-only` builds and passes the gates but has not been loaded on a NAS yet.")
    return "\n".join(out)


def main(argv):
    cmd = argv[1] if len(argv) > 1 else "ids"
    matrix = load()
    if cmd == "ids":
        print("\n".join(r["id"] for r in rows(matrix)))
    elif cmd == "row":
        json.dump(find(matrix, argv[2]), sys.stdout, indent=2)
        print()
    elif cmd == "images":
        json.dump({"images": [{"id": r["id"], "image": r["image"]} for r in rows(matrix)]},
                  sys.stdout)
        print()
    elif cmd == "emit":
        ids = argv[2:] or [r["id"] for r in rows(matrix)]
        json.dump(emit(matrix, ids), sys.stdout)
        print()
    elif cmd == "summary":
        print(summary(matrix))
    elif cmd == "check":
        problems = check(matrix)
        for p in problems:
            print("matrix: %s" % p, file=sys.stderr)
        sys.exit(1 if problems else 0)
    else:
        sys.exit("matrix.py: unknown command %r" % cmd)


if __name__ == "__main__":
    main(sys.argv)
