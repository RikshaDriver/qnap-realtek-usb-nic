#!/usr/bin/env bash
# Download + verify the kernel source and toolchain for ONE matrix target.
# Every URL/checksum comes from matrix.json - this script holds no pins.
#
#   scripts/fetch-target-artifacts.sh <target-id> <dest> [--keep-archives]
#
# Idempotent: archives already present and hash-correct are reused. Designed
# for the docker/build-env image builds (dest=/opt) and for manual builds
# (docs/manual-build.md uses dest=$PWD/.cache).
#
# Produces:
#   <dest>/kernel         kernel source tree (unpacked; NOT yet configured)
#   <dest>/kernel.config  QTS kernel .config, or a file containing
#                         "defconfig:<target>" when the row builds its own
#   <dest>/toolchain/     cross toolchain (absent when the row uses host gcc)
#   <dest>/fetched.json   computed hashes of what was fetched
#
# exit 0 everything present and verified · exit 1 verification failed
# exit 2 bad usage / unknown target / download failed
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" || exit 2
ID="${1:-}"; DEST="${2:-}"
[ -n "$ID" ] && [ -n "$DEST" ] || { echo "usage: $(basename "$0") <target-id> <dest> [--keep-archives]" >&2; exit 2; }
shift 2
keep_archives=0
for a in "$@"; do
  case "$a" in
    --keep-archives) keep_archives=1 ;;
    *) echo "unknown option: $a" >&2; exit 2 ;;
  esac
done

command -v curl >/dev/null 2>&1 || { echo "error: curl required" >&2; exit 2; }
# NOTE: no custom -A. SourceForge's bot filter 403s spoofed browser UAs and
# hands the plain curl UA the real stream; a custom "Mozilla-like" UA gets a
# ~130 KB HTML interstitial saved as the file (verified 2026-12-14).
CURL=(curl -fL --retry 8 --retry-delay 20 --retry-max-time 600 --connect-timeout 30
      --speed-limit 2048 --speed-time 120)
# SourceForge answers 503 in bursts: on 2026-12-14 two of eight image bakes died
# on it after three 5 s-spaced retries (~30 s of trying) while the mirror was
# still refusing. Every artifact here is hash-pinned in matrix.json, so waiting
# the outage out beats failing a 20-minute bake - hence 8 retries backing off 20 s
# inside a 10-minute budget, plus a speed floor that breaks a mirror trickling
# bytes forever (a wrong-size answer is caught separately, by fetch_url below).
if curl -s --retry-all-errors --max-time 2 -o /dev/null file:///dev/null 2>/dev/null; then
  # Retries transport errors too, not just the HTTP codes curl calls transient.
  # curl 7.71+ only: debian:jessie (the armv7 image) and ubuntu:20.04 are older,
  # and an unknown option would abort the fetch outright, so probe instead of
  # assuming.
  CURL+=(--retry-all-errors)
fi
if [ "${R8152_INSECURE_TLS:-0}" = "1" ]; then
  # old images (jessie) predate ISRG Root X1; every artifact here is
  # sha256/md5-pinned in matrix.json, so TLS is TOFU and the hash is the trust
  CURL+=(--insecure)
fi
PY=""
for cand in python3 python; do
  command -v "$cand" >/dev/null 2>&1 && "$cand" -c 'pass' >/dev/null 2>&1 && { PY="$cand"; break; }
done
[ -n "$PY" ] || { echo "error: python3 required to read matrix.json" >&2; exit 2; }

echo "=== fetch artifacts: $ID -> $DEST ==="
rm -rf "$DEST/kernel" "$DEST/toolchain" "$DEST/kernel.config" "$DEST/fetched.json"
ARCH="$DEST/archives"; mkdir -p "$ARCH"

# ---- flatten the row into a plan bash can consume ----------------------------
plan="$DEST/plan.tsv"
"$PY" - "$ID" > "$plan" <<'PYEOF' || exit 2
import json, sys
tid = sys.argv[1]
m = json.load(open("matrix.json", encoding="utf-8"))
row = next((r for r in m["targets"] if r["id"] == tid), None)
if row is None:
    sys.exit("unknown target id: %s" % tid)
k, t = row.get("kernel", {}), row.get("toolchain", {})
def emit(art, pfx):
    print("%s_MODE\t%s" % (pfx, art.get("mode", "none")))
    if art.get("mode") == "none":
        return
    print("%s_SHA\t%s" % (pfx, art.get("sha256") or "unknown"))
    print("%s_MD5\t%s" % (pfx, art.get("md5") or ""))
    urls = art.get("urls") or []
    for i, u in enumerate(urls, 1):
        print("%s_URL\t%d\t%s" % (pfx, i, u))
    for i, part in enumerate(art.get("parts") or [], 1):
        name, sha = part["name"], part.get("sha256") or "unknown"
        print("PART\t%d\t%s\t%s" % (i, name, sha))
        for j, u in enumerate(part.get("urls") or [], 1):
            print("PART_URL\t%d\t%d\t%s" % (i, j, u))
import os
emit(k, "KERNEL")
emit(t, "TOOLCHAIN")
ex = k.get("extract", {})
print("KERNEL_EXTRACT\t%s\t%s" % (ex.get("include", ""), ex.get("treePath", "")))
cfg = k.get("cfg", {})
if cfg.get("mode") == "defconfig":
    print("KERNEL_CFG\tdefconfig\t%s" % cfg.get("defconfigTarget", ""))
else:
    print("KERNEL_CFG\tpath\t%s\t%s" % (cfg.get("include", ""), cfg.get("path", "")))
PYEOF

# archive cache: name/sha/md5/urls gathered from plan
get_archive() { # $1=name $2=sha $3=md5 rest=urls -> $FETCHED_FILE
  local name="$1" sha="$2" md5="$3"; shift 3
  local f="$ARCH/$name"
  if [ -f "$f" ]; then
    if { [ "$sha" != "unknown" ] && printf '%s  %s\n' "$sha" "$f" | sha256sum -c --status -; } \
       || { [ "$sha" = "unknown" ] && [ -n "$md5" ] && printf '%s  %s\n' "$md5" "$f" | md5sum -c --status -; } \
       || { [ "$sha" = "unknown" ] && [ -z "$md5" ]; }; then
      echo "  cached  $name"; FETCHED_FILE="$f"; return 0
    fi
    echo "  stale   $name (hash mismatch, re-downloading)"; rm -f "$f"
  fi
  echo "  fetch   $name"
  local tmp="$f.part" u sz attempt resume
  for u in "$@"; do
    [ -n "$u" ] || continue
    attempt=1
    while [ "$attempt" -le 3 ]; do
      resume=""
      [ "$attempt" -eq 2 ] && [ -s "$tmp" ] && resume="-C -"
      if [ "$attempt" -gt 1 ]; then
        # A connection reset near the end of a 250 MB download is ordinary CDN
        # behaviour, and curl's own --retry does not cover transport errors on
        # the version ubuntu:20.04 ships (7.68): "curl: (56) OpenSSL SSL_read:
        # Connection reset by peer" with 1% left is what killed the
        # arm64-4.2.8-64k image bake on 2026-12-14, because --retry-all-errors
        # needs 7.71 and the probe above correctly leaves it off there. Retry
        # where every curl can, and resume rather than discarding 250 MB.
        have=0; [ -f "$tmp" ] && have="$(wc -c < "$tmp" 2>/dev/null || echo 0)"
        echo "  retry   $name #$attempt from ${u%%\?*} (have ${have}B)" >&2
        sleep "$((attempt * 10))"
      fi
      if "${CURL[@]}" $resume -o "$tmp" "$u"; then
        sz="$(wc -c < "$tmp" 2>/dev/null || echo 0)"
        if [ "$sz" -lt 1048576 ]; then
          # mirror interstitial / error page, not the artifact (real files here
          # are >=100 MB); fail over to the next URL instead of poisoning sha256
          echo "  reject  ${sz}B from ${u%%\?*} (looks like an interstitial)" >&2
          rm -f "$tmp"; break
        fi
        mv "$tmp" "$f"; break 2
      fi
      # Keep the partial only for the one resume attempt: a second transport
      # error means the path is bad, and a damaged partial can never resume
      # into something that passes sha256 - which stays the final arbiter.
      [ "$attempt" -eq 2 ] && rm -f "$tmp"
      attempt=$((attempt + 1))
    done
    rm -f "$tmp"
  done
  [ -f "$f" ] || return 1
  if [ "$sha" != "unknown" ]; then
    printf '%s  %s\n' "$sha" "$f" | sha256sum -c --status - || { echo "error: $name failed sha256" >&2; return 1; }
  elif [ -n "$md5" ]; then
    printf '%s  %s\n' "$md5" "$f" | md5sum -c --status - || { echo "error: $name failed md5" >&2; return 1; }
  else
    echo "  warn    $name: no published checksum, recording computed sha256 only"
  fi
  FETCHED_FILE="$f"
}

urls_for() { # $1 = KERNEL or TOOLCHAIN -> urls, ordered by index
  awk -F'\t' -v p="$1" '$1==p"_URL"{print $2 "\t" $3}' "$plan" | sort -n | cut -f2-
}

# ---- kernel ------------------------------------------------------------------
kmode="$(awk -F'\t' '$1=="KERNEL_MODE"{print $2}' "$plan")"
ksha="$(awk -F'\t' '$1=="KERNEL_SHA"{print $2}' "$plan")"
kmd5="$(awk -F'\t' '$1=="KERNEL_MD5"{print $2}' "$plan")"
read -r k_inc k_tree <<< "$(awk -F'\t' '$1=="KERNEL_EXTRACT"{print $2" "$3}' "$plan")"
k_name="$(urls_for KERNEL | head -1 | cut -d'?' -f1 | sed 's|.*/||; s|%20| |g; s|/download$||')"
combined=""

if [ "$kmode" = "tarball" ] || [ "$kmode" = "kernel-org" ]; then
  mapfile -t ku < <(urls_for KERNEL)
  get_archive "$k_name" "$ksha" "$kmd5" "${ku[@]}" || exit 2
  combined="$FETCHED_FILE"
elif [ "$kmode" = "tarballs" ]; then
  combined="$ARCH/combined-kernel.tar.gz"
  rm -f "$combined"
  part_list=()
  while IFS=$'\t' read -r _ idx name sha; do
    mapfile -t pu < <(awk -F'\t' -v i="$idx" '$1=="PART_URL" && $2==i{print $3 "\t" $4}' "$plan" | sort -n | cut -f2-)
    get_archive "$name" "$sha" "" "${pu[@]}" || exit 2
    part_list+=("$FETCHED_FILE")
  done < <(awk -F'\t' '$1=="PART"' "$plan")
  # parts are a split stream: concatenate in ascending index order
  [ ${#part_list[@]} -ge 1 ] || { echo "error: kernel mode tarballs but no parts" >&2; exit 2; }
  cat "${part_list[@]}" > "$combined"
else
  echo "error: kernel.mode '$kmode' not fetchable" >&2; exit 2
fi

[ -d "$DEST/kernel" ] || {
  tmp="$(mktemp -d)"
  echo "  unpack  $k_inc"
  tar -xf "$combined" -C "$tmp" "$k_inc" || { echo "error: pattern $k_inc not found in archive" >&2; rm -rf "$tmp"; exit 1; }
  [ -d "$tmp/$k_tree" ] || { echo "error: tree path $k_tree missing after extract" >&2; rm -rf "$tmp"; exit 1; }
  mv "$tmp/$k_tree" "$DEST/kernel"
  cfgmode="$(awk -F'\t' '$1=="KERNEL_CFG"{print $2}' "$plan")"
  if [ "$cfgmode" = "path" ]; then
    cfginc="$(awk -F'\t' '$1=="KERNEL_CFG"{print $3}' "$plan")"
    cfgpath="$(awk -F'\t' '$1=="KERNEL_CFG"{print $4}' "$plan")"
    tar -xf "$combined" -C "$tmp" "$cfginc" 2>/dev/null || true
    if [ -f "$tmp/$cfgpath" ]; then
      cp "$tmp/$cfgpath" "$DEST/kernel.config"
      echo "  config  $cfgpath"
    else
      echo "error: $cfgpath not in archive. cfgs present: $(find "$tmp" -path '*kernel_cfg*' -name '*.config' 2>/dev/null | head -8 | tr '\n' ' ')" >&2
      rm -rf "$tmp"; exit 1
    fi
  elif [ "$cfgmode" = "defconfig" ]; then
    printf 'defconfig:%s' "$(awk -F'\t' '$1=="KERNEL_CFG"{print $3}' "$plan")" > "$DEST/kernel.config"
    echo "  config  defconfig:$(awk -F'\t' '$1=="KERNEL_CFG"{print $3}' "$plan") (image build applies kernel.configTweaks)"
  fi
  rm -rf "$tmp"
}

# ---- toolchain ---------------------------------------------------------------
tmode="$(awk -F'\t' '$1=="TOOLCHAIN_MODE"{print $2}' "$plan")"
if [ "$tmode" = "apt" ]; then
  echo "  toolchain installed by the build-env image via apt (nothing to fetch)"
elif [ "$tmode" = "tarball" ]; then
  tsha="$(awk -F'\t' '$1=="TOOLCHAIN_SHA"{print $2}' "$plan")"
  tmd5="$(awk -F'\t' '$1=="TOOLCHAIN_MD5"{print $2}' "$plan")"
  t_name="$(urls_for TOOLCHAIN | head -1 | cut -d'?' -f1 | sed 's|.*/||')"
  mapfile -t tu < <(urls_for TOOLCHAIN)
  get_archive "$t_name" "$tsha" "$tmd5" "${tu[@]}" || exit 2
  mkdir -p "$DEST/toolchain"
  tar -xf "$FETCHED_FILE" -C "$DEST/toolchain" --strip-components=1
  echo "  toolchain -> $DEST/toolchain (bin: $(ls "$DEST/toolchain/bin" 2>/dev/null | head -2 | tr '\n' ' ')...)"
fi

# ---- metadata ----------------------------------------------------------------
"$PY" - "$DEST" "$ID" "$ARCH" <<'PYEOF'
import json, os, sys, hashlib, glob
dest, tid, arch = sys.argv[1:4]
def sha(p):
    h = hashlib.sha256()
    with open(p, "rb") as fh:
        for c in iter(lambda: fh.read(1 << 20), b""):
            h.update(c)
    return h.hexdigest()
parts = sorted(glob.glob(os.path.join(arch, "*.tar.gz")))
info = {"target": tid}
combined = os.path.join(arch, "combined-kernel.tar.gz")
if os.path.exists(combined):
    info["kernelArchive"] = "combined(%d parts)" % len(glob.glob(os.path.join(arch, "*.tar.gz")))
    info["kernelArchiveSha256"] = sha(combined)
else:
    for p in parts:
        info["kernelArchive"] = os.path.basename(p)
        info["kernelArchiveSha256"] = sha(p)
        break
tc = [p for p in parts + glob.glob(os.path.join(arch, "*.tar.xz")) + glob.glob(os.path.join(arch, "*.tar.bz2"))
      if "kernel" not in os.path.basename(p).lower() and "Kernel" not in os.path.basename(p)]
if os.path.isdir(os.path.join(dest, "toolchain")) and tc:
    info["toolchainArchive"] = os.path.basename(tc[0])
    info["toolchainArchiveSha256"] = sha(tc[0])
with open(os.path.join(dest, "fetched.json"), "w") as fh:
    json.dump(info, fh, indent=2); fh.write("\n")
print("  wrote   %s/fetched.json" % dest)
PYEOF

if [ "$keep_archives" -eq 0 ]; then
  rm -rf "$ARCH" "$plan"
fi
echo "=== fetch done: $ID ==="
