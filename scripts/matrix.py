#!/usr/bin/env python3
"""Read matrix.json. Single access point for every script and workflow.

  matrix.py ids                     one target id per line
  matrix.py row <id>                one target as JSON
  matrix.py abi <id>                that row's payload ABI key (e.g. armv7-4k)
  matrix.py images                  {"images":[{"id":...,"image":...}]} (workflow outputs)
  matrix.py emit <id...>            {"include":[{"id":...,"image":...,"releaseLabel":...}]}
  matrix.py summary                 GitHub Actions job-summary markdown
  matrix.py check                   structural sanity; exit 1 with reasons

Path of truth: matrix.json at the repo root. Nothing else may hardcode a
kernel version, toolchain URL, checksum or vermagic.
"""
import importlib
import json
import os
import sys


def _sibling(name):
    """Import scripts/<name>.py (these live next to this file).

    sys.path + import_module rather than importlib.util: the armv7 build image
    is Debian jessie on python 3.4, where importlib.util.module_from_spec does
    not exist yet (CI caught that as a traceback inside the module build).
    """
    here = os.path.dirname(os.path.abspath(__file__))
    if here not in sys.path:
        sys.path.insert(0, here)
    return importlib.import_module(name)


abi_mod = _sibling("abi")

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
    slots = {}
    images = {}
    for row in rows(matrix):
        rid = row.get("id", "?")
        if rid in seen:
            problems.append("duplicate id: %s" % rid)
        seen.add(rid)
        for key in ("id", "arch", "kernelrelease", "status", "image", "firmware"):
            if key not in row:
                problems.append("%s: missing key %s" % (rid, key))
        # One row, one build-env image - and the row is the only place either
        # consumer gets it from: build-env.yml bakes and pushes row["image"] for
        # row["id"], and build-target.sh pulls row["image"] to build row["id"].
        # A row that borrows another row's tag therefore (a) builds against a
        # kernel tree with a different ABI and (b) republishes that content under
        # the other row's tag, poisoning it too. Nothing else can see this: the
        # armv7-32k row pointed at the 4 KB tag for one commit, built a module
        # byte-identical to the 4 KB one, and passed every gate because vermagic
        # carries no page size (abi.note). The tag equals the row id everywhere,
        # so the invariant costs nothing to state.
        image = row.get("image")
        if isinstance(image, str) and image:
            owner = images.setdefault(image, rid)
            if owner != rid:
                problems.append("%s: image %s is also row %s's image - one of the two is "
                                "building against the wrong kernel tree, and the later bake "
                                "overwrites the other's tag" % (rid, image, owner))
            if not image.endswith(":" + rid):
                problems.append("%s: image %r is not tagged with its own id (expected ...:%s)"
                                % (rid, image, rid))
        # One kernelrelease can carry several ABIs (4.2.8 armv7 exists as 4KB
        # and 32KB pages, 4.2.8 arm64 as 4KB and 64KB) and vermagic tells you
        # none of it, so the payload path carries the abiKey:
        # modules/<kernelrelease>/<abiKey>/r8152.ko. A row without a pinned abi
        # cannot be packaged, and two rows on one slot would overwrite each other.
        abi = row.get("abi")
        if abi is None:
            problems.append("%s: missing abi block (arch, pageSizeKb, unameM, payloadKey)" % rid)
        else:
            for p in abi_mod.validate(abi):
                problems.append("%s: abi: %s" % (rid, p))
            slot = (row.get("kernelrelease"),
                    abi.get("payloadKey") if isinstance(abi, dict) else None)
            if slot in slots:
                problems.append("%s: kernelrelease %s + abiKey %s already pinned by row %s"
                                % (rid, slot[0], slot[1], slots[slot]))
            else:
                slots[slot] = rid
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
        # Status is a claim about hardware, so it has to carry the capture that
        # justifies it (docs/testing-on-device.md section 4). A pinned vermagic
        # proves the module was built for that kernel; only deviceEvidence proves
        # somebody actually loaded it on a box.
        if str(row.get("status", "")).endswith("-verified") or row.get("status") == "verified-on-device":
            if not [e for e in (row.get("deviceEvidence") or [])
                    if isinstance(e, dict) and e.get("captured")]:
                problems.append("%s: status %s but no deviceEvidence entry with a 'captured' "
                                "date" % (rid, row.get("status")))
        # build-env.yml bakes docker/build-env/Dockerfile.<id> for every row it
        # emits, so a row without that file is a red CI job, not a missing image.
        # Skipped when the directory is absent (a build-env image holds matrix.json
        # and scripts/, not the docker/ tree).
        be = os.path.join(os.path.dirname(os.path.abspath(__file__)), os.pardir,
                          "docker", "build-env")
        if row.get("id") and os.path.isdir(be) and not os.path.exists(
                os.path.join(be, "Dockerfile." + rid)):
            problems.append("%s: no docker/build-env/Dockerfile.%s (every row needs its "
                            "build-env image)" % (rid, rid))
    return problems


def mode_is_stream(art):
    return art.get("mode") in ("tarball", "kernel-org") or bool(art.get("parts"))


def emit(matrix, ids):
    inc = []
    for tid in ids:
        row = find(matrix, tid)
        inc.append({"id": row["id"], "image": row["image"], "releaseLabel": row["releaseLabel"],
                    "kernelrelease": row.get("kernelrelease"),
                    "abiKey": (row.get("abi") or {}).get("payloadKey")})
    return {"include": inc}


def summary(matrix):
    out = ["## Target matrix", "",
           "| target | kernel | abi | status | vermagic | toolchain | kernel source |",
           "| --- | --- | --- | --- | --- | --- | --- |"]
    for row in rows(matrix):
        art = row.get("kernel", {})
        src = art.get("name") or (art.get("urls") or ["?"])[0].split("/")[-1]
        tc = row.get("toolchain", {})
        tcname = tc.get("name") or "(host gcc)"
        abi = (row.get("abi") or {}).get("payloadKey") or "_unpinned_"
        out.append("| `%s` | %s | `%s` | %s | %s | %s | %s |" % (
            row["id"], row.get("kernelrelease"), abi, row.get("status"),
            row.get("vermagic") or "_unpinned (actual recorded in build-info)_",
            tcname, src))
    out.append("")
    out.append("`built-only` builds and passes the gates but has not been loaded on a NAS yet.")
    out.append("")
    out.append("`abi` is the payload key (`modules/<kernel>/<abi>/`): arch + kernel page size. "
               "Page size appears in no vermagic anywhere, and the arch token is only there on "
               "the older trees (4.2/4.14 arm64 end in `aarch64`; 5.10 dropped it), so the pair "
               "has to be stated - it cannot be read off the module.")
    return "\n".join(out)


def main(argv):
    cmd = argv[1] if len(argv) > 1 else "ids"
    matrix = load()
    if cmd == "ids":
        print("\n".join(r["id"] for r in rows(matrix)))
    elif cmd == "row":
        json.dump(find(matrix, argv[2]), sys.stdout, indent=2)
        print()
    elif cmd == "abi":
        key = (find(matrix, argv[2]).get("abi") or {}).get("payloadKey")
        if not key:
            sys.exit("matrix: %s has no abi.payloadKey" % argv[2])
        print(key)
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
