---
name: realtek-upstream-sync
description: Import a newer Realtek r8152 vendor drop (a wget/realtek-r8152-linux release tag or a Realtek tarball) into driver/ and re-apply every local fix on top of it, then reconcile matrix.json so the QNAP builds ship the new version. Use when updating or syncing to a new driver version, when scripts/check-local-fixes.sh reports a missing fix, or when an import has wiped the udev vendor entries or the kernel-compat guards.
---

# Realtek r8152 upstream sync

Bring the tree to a newer Realtek drop **without losing the fixes this repo
carries**. The drop overwrites `driver/r8152.c`, `driver/compatibility.h`,
`driver/Makefile`, `driver/50-usb-realtek-net.rules`, `driver/ReadMe.txt` and
`driver/LICENSE` wholesale, so any fix that lives only in those files
disappears unless it is replayed.

Non-negotiable order: **orient → import → replay → reconcile → verify → PR.**
Never skip orientation; a fix you did not know about is a fix you will delete.

## 0. Orient

```sh
bash scripts/check-local-fixes.sh            # what we carry right now (exit 1 = already broken)
python3 - <<'EOF'
import json
f = json.load(open("driver/local-fixes/fixes.json"))
m = json.load(open("matrix.json"))
print("fixes tracked:", f["upstream"]["trackedRef"], "| matrix tracked:", m["driver"]["trackedRef"], m["driver"]["version"])
EOF
git status --short; git log --oneline -5
```

If the check is red **before** you start, stop and fix that first: you cannot
tell your own damage apart from the import's otherwise.

## 1. Get the drop

Upstream is `wget/realtek-r8152-linux` (`vX.Y.Z` = vendor drop,
`vX.Y.Z.YYYYMMDD` = drop plus community fixes):

```sh
gh api repos/wget/realtek-r8152-linux/releases?per_page=10 \
  --jq '.[] | "\(.tag_name)\t\(.published_at)\t\(.tarball_url)"'
mkdir -p /tmp/drop && curl -sSL <tarball_url> | tar xz -C /tmp/drop --strip-components=1
```

If the user hands you a Realtek tarball or a directory, use that; the import
script takes either. Record which upstream ref you are moving to before you
start - everything below is reported against it.

## 2. Import

```sh
bash scripts/import-upstream.sh /tmp/drop <ref>     # clean tree required; commits nothing
```

It copies only `upstream.upstreamFiles` into `driver/`, shows the diffstat,
then runs the fix replay and the registry check. `git diff` afterwards must
touch **only** `driver/` vendor files. Anything else is a bug in the import,
not a change to keep.

## 3. Replay the fixes

`scripts/apply-local-fixes.sh` prints `APPLIED`, `PRESENT`, `WOULD-FUZZ` or
`FAILED` per patch.

- `FAILED` is the only interesting one. It means upstream moved the surrounding
  code. Re-apply the change by hand using the fix's `why` + `anchors` in
  `fixes.json`, then regenerate the patch against a pristine drop so it carries
  the minimum context: `bash scripts/refresh-patches.sh /ABSOLUTE/PATH/drop`
  (the script runs with `driver/` as cwd - **pass an absolute drop path**).
- `(fuzz, check the placement)` is expected every few drops - the hunk landed
  but the context drifted. Open the file and confirm the change sits where
  `anchors` says it should before trusting it, then refresh the patch so the
  next replay is clean.
- Check whether upstream now carries the fix itself (`git log`, the release
  notes, or grep the new file for the fix's `expect` strings). If it does, say
  so in the PR and set the entry's `status` to `upstream-carried` - but keep
  the `expect` check.
- **Never delete a fix or weaken an `expect` string to make the check pass.**
  If a fix genuinely no longer applies (the code it patched is gone), state the
  evidence in the PR body and remove the entry in its own commit.

## 4. Reconcile registry AND matrix

- `upstream.trackedRef`, `trackedVersion`, `trackedDate`, `referenceDropName`
  in `driver/local-fixes/fixes.json` now describe the new drop.
- `DRIVER_VERSION` at the top of `driver/r8152.c` must match the imported
  version. If it does not, you imported the wrong tree.
- `matrix.json`: `driver.version` (without leading `v`) and
  `driver.trackedRef` in the same PR - `release.yml` refuses a release tag
  that disagrees with it.
- Refresh any patch whose context moved; add new entries for anything you had
  to re-apply by hand.

## 5. Verify

```sh
bash scripts/check-local-fixes.sh                       # all registered changes present
bash scripts/build-target.sh armv7-4.2.8-alpine         # docker build-env (preferred)
bash scripts/verify-artifacts.sh armv7-4.2.8-alpine     # vermagic/kernelrelease gates
bash scripts/check-package.sh RealtekUSBNIC <new-ver>   # QPKG scaffold
git diff --stat                                         # only driver/ + registry + matrix
```

A build failure right after an import is almost always a **dropped compat guard**
(see the table in `.github/instructions/r8152.instructions.md`). Fix it in the
same branch and register it if it is ours. If docker and kernel headers are both
unavailable, say so explicitly in the PR instead of claiming it builds - CI will
build the full matrix anyway, but the PR must be honest.

## 6. Commit and PR

Two commits keep the next sync readable:

```sh
git add driver/r8152.c driver/compatibility.h driver/Makefile \
        driver/50-usb-realtek-net.rules driver/ReadMe.txt driver/LICENSE
git commit -m "Import version <new> (<upstream-ref>)"
git add driver/local-fixes/ matrix.json scripts/
git commit -m "Re-apply local fixes + bump matrix on top of <new>"
```

PR body, one line per registered fix id:

`replayed by patch` · `re-applied by hand (<why>)` · `now upstream (<evidence>)` ·
`needs a decision (<what>)`

then the tail of the build output, then anything you deliberately left alone.

## Hard rules

- Do not reformat vendor code, change tabs, or clean up unrelated lines - the
  next reviewer diffs against a 30 000-line vendor file.
- Do not "improve" a fix while replaying it; that is a separate change.
- Do not commit `*.o`, `*.ko`, `Module.symvers`, `modules.order`, `out/`, `dist/`.
- New device entries go above `LABEL="usb_realtek_net_end"` in the rules file
  (see `.github/instructions/udev-rules.instructions.md`).
- If two registered fixes conflict with each other, or a fix cannot be placed
  with confidence, open the PR as a draft and ask - do not guess.

See [reference.md](reference.md) for patch anatomy, how to test a patch offline,
and how the CI workflows fit together.
