# Upstream sync automation

How a new Realtek drop travels from upstream to a NAS, end to end. (The manual
side of step 3 is the `realtek-upstream-sync` skill; the machine side is the
Copilot coding agent.)

```
 cron 03:17 UTC  upstream-release-watch.yml
      │  gh api repos/wget/realtek-r8152-linux/releases/latest
      │  vs matrix.json driver.trackedRef      (+ Realtek.com page as second signal)
      ├─ not newer ──────────────────────────► step summary, no issue
      └─ newer ──► issue "Sync r8152 driver to vX"   (label upstream-sync,
                     assignee copilot-swe-agent[bot], deduped per ref)
                                │
                                ▼
              Copilot coding agent (copilot-setup-steps.yml has preinstalled
              build deps + kernel headers + QDK)
              follows .github/skills/realtek-upstream-sync/SKILL.md:
              orient → import → replay fixes → reconcile fixes.json+matrix.json
              → verify → branch sync/r8152-<ref> → PR
                                │
                                ▼
              ci.yml: registry gate + udev lint + package contract
                      + build ALL matrix rows in build-env images
                      + vermagic/kernelrelease gates + qpkg smoke
                                │
                                ▼
              merge → tag v<driver.version>-r1 → release.yml:
              full matrix → qpkg-build --require-all → GitHub Release
              (.qpkg + per-kernel zips + build-info.txt + SHA256SUMS.txt)
                                │
                                ▼
              NAS: App Center manual install (unsigned) → service script
              picks modules/$(uname -r)/<abiKey> (arch + page size)
              → nightly-drift keeps old rows honest
```

## The parts

| Piece | Role |
| --- | --- |
| `driver/local-fixes/fixes.json` | the contract: what we carry, why, how to prove it survived |
| `driver/local-fixes/patches/*.patch` | replayable diffs for the fixes we own |
| `matrix.json` | the other contract: what gets built, pinned how, released where |
| `scripts/import-upstream.sh` | drop in (vendor files only), fixes back on |
| `scripts/apply-local-fixes.sh` | idempotent replay: `PRESENT`/`APPLIED`/`WOULD-FUZZ`/`FAILED` |
| `scripts/check-local-fixes.sh` | the gate: every registered change still in the tree? |
| `scripts/refresh-patches.sh` | rebuild patch context vs a pristine drop (1-line context) |
| `.github/agents/realtek-upstream-sync.agent.md` | Copilot custom agent persona + hard rules |
| `.github/skills/realtek-upstream-sync/` | the procedure (+ `reference.md` for patch anatomy) |
| `.github/workflows/upstream-release-watch.yml` | the daily detector + issue opener |
| `.github/workflows/ci.yml` | the gate (also callable; nightly-drift runs it nightly) |
| `.github/workflows/build-env.yml` | keeps kernel/toolchain images matching matrix.json |
| `.github/workflows/release.yml` | tag-driven publication |

## Alternative triggers

| Want | Do |
| --- | --- |
| start a sync from your laptop | `gh issue create` a titled "Sync r8152 driver to vX" with label `upstream-sync`, assign `copilot-swe-agent[bot]` |
| just the detection | run `upstream-release-watch.yml` manually with *dry run* on |
| rebuild images after changing pins | `build-env.yml` auto-triggers on `matrix.json`/`docker/**` changes |
| catch bit-rot on pins and toolchains | already automatic: nightly-drift, weekly-ish by schedule |

## Honest limits

- The watch workflow detects **wget/realtek-r8152-linux releases**; the
  Realtek.com page is scraped best-effort into the issue body (their download
  ids are static, the page layout is not contractual).
- CI compiles the pre-4.3 branch of `strlcpy` guards only via the
  `armv7-4.2.8-alpine` build-env image — that is why the image exists; a
  headers-only runner can never compile that branch.
- `copilot-swe-agent[bot]` assignment needs the Copilot coding agent enabled
  on the repo; the workflow warns instead of failing when it isn't.
- Release rows ship at their `status`: nothing pretends a `built-only` row was
  device-tested.
