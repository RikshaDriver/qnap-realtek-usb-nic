# QDK / QPKG Reference Notes (for qnap-realtek-usb-nic)

Compiled 2026-12-14 by subagent `qdk-reference`, from QDK **v2.5.4** sources (the current
release as of this writing) plus official QNAP docs and community examples. Every claim is
sourced; items that could not be fully verified are marked **[unverified]**.

Primary sources:

- QDK repo: <https://github.com/qnap-dev/QDK> — files cited by repo path
  (`shared/bin/qbuild`, `shared/scripts/qinstall.sh`, `shared/template/qpkg.cfg`,
  `shared/template/package_routines`, `shared/template/shared/init.sh`,
  `docs/QDK-Developer-Guide.md`, `README.md`, `debian/qbuild.1`).
- QPKG Development Guidelines (QNAP, last modified 2023-07-07):
  <https://www.qnap.com/en-au/how-to/tutorial/article/qpkg-development-guidelines>
- QDK Quick Start Guide (gitbook mirror of the old official PDF):
  <https://cheng-yuan-hong.gitbook.io/qdk-quick-start-guide/>
- openEuler Docker image `openeuler/qdk`: <https://hub.docker.com/r/openeuler/qdk> and its
  Dockerfile in `openeuler-mirror/openeuler-docker-images` (GitHub mirror of the openEuler
  image repo, which lives on gitcode/atomgit).

---

## 1. Scaffolding a package: `qbuild --create-env`

Usage (identical on NAS and on a Linux build host with the deb installed, and inside the
Docker image):

```sh
# On NAS: cd `getcfg QDK Install_Path -f /etc/config/qdk.conf`
qbuild --create-env MyQPKG
cd MyQPKG
```

(`docs/QDK-Developer-Guide.md` §4 “Quick Start”; same commands in the gitbook
“Build Your Own QPKG” page.)

`create_env` copies the whole `shared/template/` tree to `./MyQPKG/`, renames
`shared/init.sh` → `shared/<NAME>.sh`, drops an empty `build/` dir, and generates a sample
`build_sign.csv` (lines `v1,build_sign.cer,build_sign.cms`). Resulting tree, as printed by
`create_env` and shown in the gitbook (QDK 2.5.4):

```
MyQPKG/
├── qpkg.cfg              # from shared/template/qpkg.cfg
├── package_routines      # from shared/template/package_routines
├── shared/
│   └── MyQPKG.sh         # from shared/template/shared/init.sh (renamed)
├── icons/                # template icons (may be placeholder/empty)
├── config/               # files installed OUTSIDE the QPKG dir (mirror of /)
├── build/                # output dir (created, empty)
├── arm-x19/  arm-x31/  arm-x41/  arm_64/
├── x86/  x86_64/  x86_ce53xx/
└── build_sign.csv        # generated sample for QNAP code signing
```

Template files to quote/copy (repo paths):

| Scaffold file | Repo template path |
|---|---|
| `qpkg.cfg` | [`shared/template/qpkg.cfg`](https://github.com/qnap-dev/QDK/blob/master/shared/template/qpkg.cfg) (115 lines, 4406 B) |
| `package_routines` | [`shared/template/package_routines`](https://github.com/qnap-dev/QDK/blob/master/shared/template/package_routines) (4445 B) |
| `shared/<NAME>.sh` | [`shared/template/shared/init.sh`](https://github.com/qnap-dev/QDK/blob/master/shared/template/shared/init.sh) |

Notes:

- The template ships **no `arm-x09/` directory** although `arm-x09` is a supported arch
  (it was dropped with the oldest Marvell armv5 models; add the dir manually if needed).
- `qbuild` discovers architectures **by directory name**: any non-empty directory named
  exactly one of `arm-x09 arm-x19 arm-x31 arm-x41 arm_64 x86 x86_ce53xx x86_64` is built
  for; only `shared/` (or `QDK_DATA_FILE`) present ⇒ a “generic” package
  (`shared/bin/qbuild`, `assign_defaults` / arch auto-detection).
- Whitespace/newlines in the templates matter: scripts are run through `sh`; keep LF
  endings (hooyao’s `build_qpkg.sh` runs `dos2unix` over `*.sh`/`package_routines` before
  `qbuild` for exactly this CI reason).

### 1.1 Verbatim `qpkg.cfg` template (QDK 2.5.4, `shared/template/qpkg.cfg`)

Byte-length-verified against the repo blob (4406 B). Lines that are active by default:
`QPKG_NAME`, `QPKG_VER="0.1"`, `QPKG_AUTHOR`, `QPKG_RC_NUM="101"`,
`QPKG_SERVICE_PROGRAM`, `QTS_MINI_VERSION="4.1.0"` — everything else commented.

```sh
# Name of the packaged application.
QPKG_NAME=""
# Display name shown on QTS Web UI (defaults to QPKG_NAME if not set).
#QPKG_DISPLAY_NAME=""
# Version of the packaged application. 
QPKG_VER="0.1"
# Author or maintainer of the package
QPKG_AUTHOR=""
# License for the packaged application
#QPKG_LICENSE=""
# One-line description of the packaged application
#QPKG_SUMMARY=""

# Preferred number in start/stop sequence.
QPKG_RC_NUM="101"
# Path to the shell script for starting and stopping the application (shows start/stop button in App Center).
QPKG_SERVICE_PROGRAM=""

# When set to 1, hides the start/stop button in App Center while still running the service script on enable/disable.
#QPKG_DISABLE_APPCENTER_UI_SERVICE=1

# Specifies any packages required for the current package to operate.
#QPKG_REQUIRE="Python >= 2.7"
# Replace the QPKG_REQUIRE message displayed in the system log
#QPKG_REQUIRE_MSG=""
# Specifies packages that conflict with this package and cannot be installed simultaneously.
#QPKG_CONFLICT="Python"
# Name of configuration file (multiple definitions are allowed).
#QPKG_CONFIG="myApp.conf"
#QPKG_CONFIG="/etc/config/myApp.conf"
# Port number used by service program.
#QPKG_SERVICE_PORT=""
# Location of file with running service's PID
#QPKG_SERVICE_PIDFILE=""
# Relative path to web interface
#QPKG_WEBUI=""
# Port number for the web interface.
#QPKG_WEB_PORT=""
# Port number for the SSL web interface.
#QPKG_WEB_SSL_PORT=""

# Enable QTS HTTP Proxy so clients connect to the QPKG via the QTS HTTP port (default 8080).
# Useful when the QPKG has its own HTTP service port but needs to be reachable via myQNAPcloud.
#QPKG_USE_PROXY="1"
#QPKG_PROXY_PATH="/qpkg_name"

# Desktop Application (since QTS 4.1)
# Controls how the QPKG Web UI is opened: 0=new browser tab, 1=iFrame on QTS desktop, 2=desktop only (since QTS 4.4.1).
#QPKG_DESKTOP_APP="1"
# Default inner width of the desktop application window (since QTS 4.1, max: 1178).
#QPKG_DESKTOP_APP_WIN_WIDTH=""
# Default inner height of the desktop application window (since QTS 4.1, max: 600).
#QPKG_DESKTOP_APP_WIN_HEIGHT=""

# Minimum QTS version requirement
QTS_MINI_VERSION="4.1.0"

# Target volume for installation or migration.
# 0: use default volume (no selection prompt)
# 1: support installation to a selected volume
# 2: support migration to a selected volume
# 3 (1+2): support both installation and migration to a selected volume
# 4: support installation to a selected volume without a default volume
#QPKG_VOLUME_SELECT="0"
# Timeout in seconds for starting and stopping the QPKG service (since QTS 4.1.0).
# Format: "start_timeout,stop_timeout"
#QPKG_TIMEOUP="10,30"

# Controls which users see this QPKG in the QTS Main menu (requires QPKG_WEBUI to be set).
# 0: admin only, 1(default): administrators, 2: all NAS users.
#QPKG_VISIBLE="2"
#
# Overrides QPKG_VISIBLE to restrict who can see this QPKG.
# 1: administrators only, 2: all NAS users, 3(default): no restriction (follow QPKG_VISIBLE).
#QPKG_FORCE_VISIBLE="3"

# Distribution type for compatibility checks
# 0(default): QPKG updates are published via PGM-maintained XML
# 1: QPKG updates are not published via PGM-maintained XML
#QPKG_DISTRIBUTION_TYPE="0"

# Callback script invoked after a shared folder is created / before a shared folder is removed.
#QPKG_SHARE_ADD_ACTION=""
#QPKG_SHARE_DEL_ACTION=""

# Callback script invoked after a volume is mounted / before a volume is unmounted.
#QPKG_MOUNT_ACTION=""
#QPKG_UNMOUNT_ACTION=""

# Callback script invoked before a volume enters / after a volume leaves Read/Delete mode.
#QPKG_ENTER_READDELETE_ACTION=""
#QPKG_LEAVE_READDELETE_ACTION=""

# For Hero FW 5.2.x
#QPKG_ENTER_HERO_NOTICE_LOW_ACTION=""
#QPKG_LEAVE_HERO_NOTICE_LOW_ACTION=""

#QPKG_ENTER_HERO_CAUTION_LOW_ACTION=""
#QPKG_LEAVE_HERO_CAUTION_LOW_ACTION=""

#QPKG_ENTER_HERO_WARNING_LOW_ACTION=""
#QPKG_LEAVE_HERO_WARNING_LOW_ACTION=""

#QPKG_ENTER_HERO_CRITICAL_LOW_ACTION=""
#QPKG_LEAVE_HERO_CRITICAL_LOW_ACTION=""

# Timeout in seconds for action callbacks above. Defaults to 15 seconds if not set.
#QPKG_ACTION_TIMEOUT=""

# For QNAP code signing (currently can be done only inside QNAP)
# Uncomment the following four options if you want to enable code signing for this QPKG
#QNAP_CODE_SIGNING="0"
#QNAP_CODE_SIGNING_SERVER_IP="codesigning.qnap.com.tw"
#QNAP_CODE_SIGNING_SERVER_PORT="5001"
#QNAP_CODE_SIGNING_CSV="build_sign.csv"
```

> **[template bug, verified]** Line 67 of the template is `#QPKG_TIMEOUP="10,30"` —
> “TIMEOUP” is a typo present in the QDK 2.5.4 template itself. The key that qinstall
> registers is `QPKG_TIMEOUT` (per the developer guide key table and the 2.2.13 changelog
> “Add Timeout … function in qpkg.cfg”). If you need start/stop timeouts, set
> `QPKG_TIMEOUT="10,30"` in your own `qpkg.cfg`, not the template spelling.

### 1.2 Verbatim `package_routines` template (QDK 2.5.4, `shared/template/package_routines`)

Fetched raw from `shared/template/package_routines` (4445 B). Everything is commented; the
file doubles as documentation of the variables available inside hooks (section 4.2):

```sh
######################################################################
# List of available definitions (it's not necessary to uncomment them)
######################################################################
###### Command definitions #####
#CMD_AWK="/bin/awk"
#CMD_CAT="/bin/cat"
#CMD_CHMOD="/bin/chmod"
#CMD_CHOWN="/bin/chown"
#CMD_CP="/bin/cp"
#CMD_CUT="/bin/cut"
#CMD_DATE="/bin/date"
#CMD_ECHO="/bin/echo"
#CMD_EXPR="/usr/bin/expr"
#CMD_FIND="/usr/bin/find"
#CMD_GETCFG="/sbin/getcfg"
#CMD_GREP="/bin/grep"
#CMD_GZIP="/bin/gzip"
#CMD_HOSTNAME="/bin/hostname"
#CMD_LN="/bin/ln"
#CMD_LOG_TOOL="/sbin/log_tool"
#CMD_MD5SUM="/bin/md5sum"
#CMD_MKDIR="/bin/mkdir"
#CMD_MV="/bin/mv"
#CMD_RM="/bin/rm"
#CMD_RMDIR="/bin/rmdir"
#CMD_SED="/bin/sed"
#CMD_SETCFG="/sbin/setcfg"
#CMD_SLEEP="/bin/sleep"
#CMD_SORT="/usr/bin/sort"
#CMD_SYNC="/bin/sync"
#CMD_TAR="/bin/tar"
#CMD_TOUCH="/bin/touch"
#CMD_WGET="/usr/bin/wget"
#CMD_WLOG="/sbin/write_log"
#CMD_XARGS="/usr/bin/xargs"
#CMD_7Z="/usr/local/sbin/7z"
#
###### System definitions #####
#SYS_EXTRACT_DIR="$(pwd)"
#SYS_CONFIG_DIR="/etc/config"
#SYS_INIT_DIR="/etc/init.d"
#SYS_STARTUP_DIR="/etc/rcS.d"
#SYS_SHUTDOWN_DIR="/etc/rcK.d"
#SYS_RSS_IMG_DIR="/home/httpd/RSS/images"
#SYS_QPKG_DATA_FILE_GZIP="./data.tar.gz"
#SYS_QPKG_DATA_FILE_BZIP2="./data.tar.bz2"
#SYS_QPKG_DATA_FILE_7ZIP="./data.tar.7z"
#SYS_QPKG_DATA_CONFIG_FILE="./conf.tar.gz"
#SYS_QPKG_DATA_MD5SUM_FILE="./md5sum"
#SYS_QPKG_DATA_PACKAGES_FILE="./Packages.gz"
#SYS_QPKG_CONFIG_FILE="$SYS_CONFIG_DIR/qpkg.conf"
#SYS_QPKG_CONF_FIELD_QPKGFILE="QPKG_File"
#SYS_QPKG_CONF_FIELD_NAME="Name"
#SYS_QPKG_CONF_FIELD_VERSION="Version"
#SYS_QPKG_CONF_FIELD_ENABLE="Enable"
#SYS_QPKG_CONF_FIELD_DATE="Date"
#SYS_QPKG_CONF_FIELD_SHELL="Shell"
#SYS_QPKG_CONF_FIELD_INSTALL_PATH="Install_Path"
#SYS_QPKG_CONF_FIELD_CONFIG_PATH="Config_Path"
#SYS_QPKG_CONF_FIELD_WEBUI="WebUI"
#SYS_QPKG_CONF_FIELD_WEBPORT="Web_Port"
#SYS_QPKG_CONF_FIELD_SERVICEPORT="Service_Port"
#SYS_QPKG_CONF_FIELD_SERVICE_PIDFILE="Pid_File"
#SYS_QPKG_CONF_FIELD_AUTHOR="Author"
#SYS_QPKG_CONF_FIELD_RC_NUMBER="RC_Number"
##
## The following variables are assigned values at run-time.
#SYS_HOSTNAME=$($CMD_HOSTNAME)
## Data file name (one of SYS_QPKG_DATA_FILE_GZIP, SYS_QPKG_DATA_FILE_BZIP2,
## or SYS_QPKG_DATA_FILE_7ZIP)
#SYS_QPKG_DATA_FILE=
## Base location.
#SYS_QPKG_BASE=""
## Base location of QPKG installed packages.
#SYS_QPKG_INSTALL_PATH=""
## Location of installed software.
#SYS_QPKG_DIR=""
## If the QPKG should be enabled or disabled after the installation/upgrade.
#SYS_QPKG_SERVICE_ENABLED=""
## Architecture of the device the QPKG is installed on.
#SYS_CPU_ARCH=""
## Name and location of system shares
#SYS_PUBLIC_SHARE=""
#SYS_PUBLIC_PATH=""
#SYS_DOWNLOAD_SHARE=""
#SYS_DOWNLOAD_PATH=""
#SYS_MULTIMEDIA_SHARE=""
#SYS_MULTIMEDIA_PATH=""
#SYS_RECORDINGS_SHARE=""
#SYS_RECORDINGS_PATH=""
#SYS_USB_SHARE=""
#SYS_USB_PATH=""
#SYS_WEB_SHARE=""
#SYS_WEB_PATH=""
## Path to ipkg or opkg package tool if installed.
#CMD_PKG_TOOL=
#
######################################################################
# All package specific functions shall call 'err_log MSG' if an error
# is detected that shall terminate the installation.
######################################################################
#
######################################################################
# Define any package specific operations that shall be performed when
# the package is removed.
######################################################################
#PKG_PRE_REMOVE="{
#}"
#
#PKG_MAIN_REMOVE="{
#}"
#
#PKG_POST_REMOVE="{
#}"
#
######################################################################
# Define any package specific initialization that shall be performed
# before the package is installed.
######################################################################
#pkg_init(){
#}
#
######################################################################
# Define any package specific requirement checks that shall be
# performed before the package is installed.
######################################################################
#pkg_check_requirement(){
#}
#
######################################################################
# Define any package specific operations that shall be performed when
# the package is installed.
######################################################################
#pkg_pre_install(){
#}
#
#pkg_install(){
#}
#
#pkg_post_install(){
#}
```

### 1.3 `shared/init.sh` template (becomes `shared/<NAME>.sh`)

Repo path `shared/template/shared/init.sh`. Core of the QTS service contract
(verbatim structure):

```sh
CONF=/etc/config/qpkg.conf
QPKG_NAME="<NAME>"
QPKG_ROOT=`/sbin/getcfg $QPKG_NAME Install_Path -f ${CONF}`
export QNAP_QPKG=$QPKG_NAME

case "$1" in
  start)
    ENABLED=$(/sbin/getcfg $QPKG_NAME Enable -u -d FALSE -f $CONF)
    if [ "$ENABLED" != "TRUE" ]; then
      echo "$QPKG_NAME is disabled."
      exit 1
    fi
    : start daemons ;;
  stop)   : stop daemons ;;
  restart) $0 stop; $0 start ;;
  remove) : cleanup ;;
  *) echo "Usage: $0 {start|stop|restart|remove}"; exit 1
esac
```

`export QNAP_QPKG=$QPKG_NAME` is there so QTS Resource Monitor can attribute child
processes to the app (QPKG guidelines changelog entry 2.2.15: “Add `export QNAP_QPKG`
session in sample start script. It is for Resource Monitor to monitor the folk process of
your QPKG.”).

---

## 2. `qpkg.cfg` key reference

### 2.1 Required vs optional (from `shared/bin/qbuild`)

`check_mandatory_definitions` in `shared/bin/qbuild` **errors out** if any of
`QPKG_NAME`, `QPKG_VER`, `QPKG_AUTHOR` is empty. `QPKG_SERVICE_PROGRAM` empty is only a
warning (“QPKG_SERVICE_PROGRAM: not defined” path — no start/stop linkage). Everything
else is optional.

### 2.2 Name and version limits (the CI-relevant quirks)

From `shared/bin/qbuild`:

- `QPKG_NAME`: max **40 chars**, no spaces (validated); however the **binary tail only
  stores 20 chars** — `add_qpkg_tail` warns `QPKG_NAME: the length of $QPKG_NAME must be
  less than or equal to 20; name truncated.` and truncates for the tail. Keep names ≤20
  chars so App Center metadata inside the file matches the filename.
- `QPKG_VER`: **truncated to 10 characters** by `truncate_qpkg_version`
  (`max_qpkg_ver_len=10`); `qbuild` *rewrites* `qpkg.cfg` via `edit_qpkg_config` when this
  happens. 10 chars is what the 100-byte tail field can hold (see §6). A version like
  `1.26.0.1.20250217` silently becomes `1.26.0.1.2`. Use short versions
  (`2.21.4`, `1.26.3`) and put build stamps in the filename via `--build-number`, not in
  `QPKG_VER`. (README changelog for 2.5.1/2.5.2 records a revert of a truncation change so
  versions that fit the 10-char field, e.g. `0.1.1.2101`, are preserved verbatim.)
- `QPKG_RC_NUM`: start/stop sequence number (template default `"101"`); must be numeric —
  used as `1000-RC_NUM` for the shutdown link (see §4.4).
- `QTS_MINI_VERSION` / `QTS_MAX_VERSION`: firmware range; `qinstall.sh`’s
  `check_qts_version` compares against `getcfg "System" "Build Ver" -f /etc/version.conf`
  and aborts installation outside the range. (Note the historical spelling **MINI**, not
  MIN.)
- `QPKG_RELEASE`: not set by hand — `qbuild --build-number N` sets it and it is appended
  to the *output filename* only (`${QPKG_NAME}_${QPKG_VER}-${N}[_arch].qpkg`), per
  `create_qpkg` and the developer guide §9.
- `--build-version V` (qbuild flag) **overwrites `QPKG_VER` in qpkg.cfg** before building
  — handy in CI (single source of truth is your version var/tag).

### 2.3 Keys that do **not** exist in QDK 2.5.4 (searched `qbuild`, `qinstall.sh`,
### templates, developer guide)

| Key | Status |
|---|---|
| `QPKG_ARCH` / `QPKG_PLATFORM` | **Does not exist.** Architecture is encoded in the payload tar names + arch dirs (§3). |
| `QPKG_KERNEL_DEP` | **Does not exist.** No kernel-version dependency mechanism in QDK. See §8. |
| `QPKG_DIR_TOTAL_SIZE` | **Not found** anywhere in QDK 2.5.4 sources. |
| `QPKG_CONFIG_DIR` | Exists but **deprecated**: `qbuild` warns; “The new upgrade handling means that QPKG_CONFIG_DIR has no effect any longer and can be removed” (QNAP guidelines page, History 2.0); use `config/` dir or `QDK_DATA_FILE_CONFIG` instead (dev guide §5/§10). |
| `QPKG_SHARE_DIR`, `QPKG_DATA_DIR` | **Not found in QDK** (these are QSDK/legacy-SDK runtime vars; QDK-era packages derive paths from `qpkg.conf`, see §4.3). **[unverified]** outside QDK docs. |

### 2.4 Other useful keys (template comments above are authoritative)

- `QPKG_DISPLAY_NAME` — name shown in QTS UI (defaults to `QPKG_NAME`).
- `QPKG_CONFIG` — repeatable; registers config files for backup/restore across upgrades
  (`store_config`/`restore_config` in `qinstall.sh`, `.qdkorig`/`.qdksave` handling).
- `QPKG_VISIBLE` / `QPKG_FORCE_VISIBLE` — main-menu visibility (needs `QPKG_WEBUI`).
- `QPKG_DISTRIBUTION_TYPE` — `0` (default) updates published via QNAP PGM XML, `1` not
  published (relevant for App Center updates, §7.3).
- `QPKG_VOLUME_SELECT` — 0–4 volume selection/migration (requires QTS ≥ 4.2.1, guidelines
  changelog 2.2.9).
- `QPKG_DISABLE_APPCENTER_UI_SERVICE=1` — hide start/stop buttons; service script still
  run on enable/disable (registers as `Alt_Shell` in qpkg.conf).
- `QPKG_USE_PROXY`/`QPKG_PROXY_PATH`, `QPKG_DESKTOP_APP*`, `QPKG_WEBUI`, ports, action
  callbacks (`QPKG_MOUNT_ACTION`, etc.) — see template.
- `QNAP_CODE_SIGNING*` — QNAP-internal code signing only (needs QNAP CA; irrelevant for
  community packages).

---

## 3. Multi-platform packages: how architecture actually works

### 3.1 Build side (`shared/bin/qbuild`)

- Recognised arch names (usage/man + `assign_defaults`):
  **`arm-x09` `arm-x19` `arm-x31` `arm-x41` `arm_64` `x86` `x86_ce53xx` `x86_64`**, plus
  **generic** (no arch dirs, only `shared/`).
- Auto-detection: every **non-empty** directory whose name exactly matches an arch makes
  that arch part of the build. `--build-arch ARCH` (repeatable) restricts/builds
  specific archs; one `.qpkg` **per architecture** is produced (plus optionally one
  generic run). File names: `${QPKG_NAME}_${QPKG_VER}[_-release][_arch].qpkg`
  (`create_qpkg`: `model="_$arch"`, `release="-$QPKG_RELEASE"`).
- A **single qpkg may carry several arch payloads**: `create_data_package` builds the
  shared data first, then each arch dir, into one `data.tar.{gz|bz2|7z|xz}` per output
  package; inside the qpkg the payload tars are named `${QPKG_NAME}.${arch}.tar.gz`
  (generic/shared payload: plain `${QPKG_NAME}...` names). Arch files are layered *after*
  shared so “arch files can override shared files” (dev guide §3 table).
- `x86_64` vs `x86_ce53xx` both 32/64-bit Intel: `ce53xx` is the Cavium/Lakeport-class ARM
  … **no** — it is the x86 CE53xx SoC family (e.g. TS-269/451 era, guidelines changelog
  2.2.4 lists `ce53xx(TS-269H)`); NAS models decide it via the platform check below.
  Practically: modern x86/AMD64 NAS ⇒ `x86_64`; build `x86_ce53xx` only if you must
  support those legacy units.

### 3.2 Install side (`shared/scripts/qinstall.sh`) — runtime platform selection

`qinstall.sh` runs on the NAS from the extracted header. It selects the payload **by CPU
type, `uname -m`** — *not* by a qpkg.cfg key, *not* by uLinux.conf. Verbatim:

```sh
assign_arch(){
    case "$(/bin/uname -m)" in
        armv5tejl) SYS_CPU_ARCH="arm-x09" ;;
        armv5tel)  SYS_CPU_ARCH="arm-x19" ;;
        armv7l)    SYS_CPU_ARCH="arm-x41" ;;
        aarch64)   SYS_CPU_ARCH="arm_64" ;;
        i*86)      SYS_CPU_ARCH="x86" ;;
        x86_64)    SYS_CPU_ARCH="x86_64" ;;
        *)         SYS_CPU_ARCH= ;;
    esac
}
```

Note `armv7l` maps to **`arm-x41`** (there is no runtime mapping to `arm-x31`; `arm-x31`
payloads are gated by the header check instead).

Additionally, the **qbuild-generated header script** rejects wrong models before qinstall
ever runs (`add_qpkg_header` in `shared/bin/qbuild`): each arch has a `cpu_arch` check and
a platform-reject list, e.g. `arm-x31) cpu_arch="armv7l" reject_platform="ARM_AL"` and
`x86_ce53xx: i686, reject X86_LAKEPORT|X86_ATOM`, with
`reject_platform=$(/sbin/getcfg "" Platform -f /etc/platform.conf)`.
So the platform identifiers live in **`/etc/platform.conf` (`Platform` key)**;
`/etc/default_config/uLinux.conf` is used by qinstall only for NAS/system detection
(`SYS_DEFAULT_ULINUX_CONF`) and `/etc/version.conf` for the QTS-version check.

- The payload matching the machine is the tar member named
  `*${QPKG_NAME}.${SYS_CPU_ARCH}*`; generic packages extract `${QPKG_NAME}*` members
  (extract/selection logic in `qinstall.sh` `main`/`install`: `install(){ ... extract_data
  "$SYS_QPKG_DATA_FILE" ... }` after `main` picks whichever of
  `./data.tar.gz|bz2|7z|xz` exists).
- **Everything is extracted flat into the QPKG dir**:
  `extract_data(){ ... local root_dir="${2:-$SYS_QPKG_DIR}"; ... $CMD_TAR xvf "$archive"
  -C "$root_dir" ... }`. Contents of `shared/` **and** of the matching arch directory end
  up side-by-side at `/share/CACHEDEV1_DATA/.qpkg/<Name>/`. There is no
  `.qpkg/<Name>/<arch>/` folder after install, and the non-matching arch payloads are
  never unpacked.

### 3.3 Reference pattern for one-binary-per-arch

Official mechanism (what QDK uses itself and what hooyao does): keep per-arch files in
per-arch build dirs (`x86_64/r8152.ko`, `arm_64/r8152.ko`, …); each device gets them at
`$SYS_QPKG_DIR/<file>` automatically. If instead you ship **free-standing folders** (e.g.
`shared/libs/x86_64/`, `shared/libs/aarch64/`), you must do runtime selection yourself in
`package_routines`/service script with `uname -m` (`aarch64|x86_64|armv7l …`). Both work;
the arch-dir way is what the installer understands natively, and `uname -m` strings equal
the right column of `assign_arch` (`x86_64`→`x86_64`, `aarch64`→`arm_64`, `armv7l`→`arm-x41`,
note `armv7l` ≠ `arm-x31`).

Also: a package built for only some archs simply rejects installation on others (header
`arch_ok` fails); it does not fall back to shared-only.

---

## 4. `package_routines`, install lifecycle, boot contract

### 4.1 Invocation order (verbatim, `shared/scripts/qinstall.sh`)

`package_routines` is a **shell file sourced by qinstall.sh** (developer guide §6), so all
`QPKG_*` from `qpkg.cfg`, all `SYS_*`/`CMD_*` below, and helper functions (`err_log`,
`set_qpkg_field`, `add_qpkg_config`, `set_qpkg_config`) are in scope in your hooks.

```sh
main(){
    ...
    init                # pick data file (gz/bz2/7z/xz), paths, arch, uninstall check
    check_requirements  # QPKG_REQUIRE / QPKG_CONFLICT / QTS version (pkg_check_requirement)
    pre_install         # pkg_pre_install (+ backup of old config on upgrade)
    set_progress_before_install
    install             # extract_data "$SYS_QPKG_DATA_FILE"; extract_config; restore_config; pkg_install
    set_progress_after_install
    post_install        # remove_obsolete_files; copy_qpkg_icons; link_start_stop_script; register_qpkg; pkg_post_install
    create_uninstall_script
    ...
}
```

Hooks (define only what you need; `err_log "msg"` terminates the install):

1. `pkg_init` — before anything (called from `init`).
2. `pkg_check_requirement` — requirement checks.
3. `pkg_pre_install` — after old files still intact (upgrade = “new version installed over
   the old version and then any obsolete files are removed. No other files are removed”,
   guidelines History 2.0 — so *don’t* `rm -rf $SYS_QPKG_DIR` yourself on upgrade).
4. `pkg_install` — after the payload was extracted into `$SYS_QPKG_DIR`.
5. `pkg_post_install` — after icons/service-link/registration done.

Removal hooks are **shell-string variables** (not functions), eval’d by the generated
`$SYS_QPKG_DIR/.uninstall.sh` — the file QTS/App Center “Remove” executes; it first runs
the service script `stop` + `remove` when `QPKG_SERVICE_PROGRAM` is set:

```sh
PKG_PRE_REMOVE="{ ... }"   # before files removed
PKG_MAIN_REMOVE="{ ... }"  # instead-of default removal section
PKG_POST_REMOVE="{ ... }"  # after removal
```

(All six hook names and the string form are as shipped in `shared/template/package_routines`.)

File bookkeeping: qinstall logs extracted members into `$SYS_QPKG_DIR/.list` and uses it +
`built_version`/`built_info` (md5 manifest of `shared/` built by qbuild) for
`remove_obsolete_files` on upgrade — another reason to let QDK manage file removal.

### 4.2 Runtime environment available inside hooks

Assigned by `qinstall.sh` (verbatim block from the script header, mirrored in the template
§1.2): `CMD_*` wrappers (`CMD_GETCFG=/sbin/getcfg`, `CMD_SETCFG`, `CMD_TAR`, `CMD_MD5SUM`,
`CMD_7Z=/usr/local/sbin/7z`, …) and `SYS_*`:
`SYS_EXTRACT_DIR=$(pwd)` (temp extraction dir), `SYS_CONFIG_DIR=/etc/config`,
`SYS_INIT_DIR=/etc/init.d`, `SYS_STARTUP_DIR=/etc/rcS.d`, `SYS_SHUTDOWN_DIR=/etc/rcK.d`,
`SYS_RSS_IMG_DIR=/home/httpd/RSS/images`, `./data.tar.{gz,bz2,7z,xz}`,
`./conf.tar.gz`, `./md5sum`, `./Packages.gz`, `SYS_QPKG_CONFIG_FILE=/etc/config/qpkg.conf`,
`SYS_DEFAULT_ULINUX_CONF=/etc/default_config/uLinux.conf`, plus runtime:
`SYS_QPKG_BASE`, `SYS_QPKG_INSTALL_PATH`, `SYS_QPKG_DIR`, `SYS_QPKG_SERVICE_ENABLED`,
`SYS_CPU_ARCH`, share names/paths (`SYS_PUBLIC_*`, `SYS_DOWNLOAD_*`, `SYS_MULTIMEDIA_*`,
`SYS_RECORDINGS_*`, `SYS_USB_*`, `SYS_WEB_*`), `CMD_PKG_TOOL`.

Installation path convention: `SYS_QPKG_INSTALL_PATH` is derived from where the volume data
directory sits; on modern single/dual-volume NAS that is
**`/share/CACHEDEV1_DATA/.qpkg`**, so `SYS_QPKG_DIR=/share/CACHEDEV1_DATA/.qpkg/<QPKG_NAME>`
(older/RAID units: `/share/HDA_DATA/.qpkg/...`; the gitbook screenshots show both
`/share/HDA_DATA/.qpkg/QDK` and `/share/CACHEDEV1_DATA/.qpkg/QDK`). Never hardcode it —
the installer honours the volume chosen in App Center (`QPKG_VOLUME_SELECT`), and QTS can
migrate packages. **After install, the only durable way to find your own location is:**

```sh
QPKG_ROOT=$(/sbin/getcfg "$QPKG_NAME" Install_Path -f /etc/config/qpkg.conf)
```

(the init.sh template and hooyao’s service script and package_routines all do exactly this).

### 4.3 Runtime environment for the service script (start/stop)

The service script is invoked by QTS/init with just `start|stop|restart|remove` as `$1`;
**no QPKG_* environment is documented or present in QDK sources**. The variables
`QPKG_NAME`, `QPKG_VER`, `QPKG_DIR`, `QPKG_SHARE_DIR`, `QPKG_DATA_DIR`, `QPKG_CONFIG_DIR`
that appear in older QSDK docs/forums are **not set by QDK-era QTS** per anything
inspectable in QDK (they are simply not referenced anywhere in qinstall.sh/templates).
Treat them as **[unverified]**; derive `QPKG_ROOT` via `getcfg` as above. (`QNAP_QPKG` is
self-exported by your own script, not by QTS.)

### 4.4 Boot / start-stop contract (verbatim, `shared/scripts/qinstall.sh`)

```sh
link_start_stop_script(){
    if [ -n "$QPKG_SERVICE_PROGRAM" ]; then
        $CMD_ECHO "Link service start/stop script: $QPKG_SERVICE_PROGRAM"
        [ -f "$SYS_QPKG_DIR/$QPKG_SERVICE_PROGRAM" ] || err_log "$QPKG_SERVICE_PROGRAM: no such file"
        $CMD_LN -sf "$SYS_QPKG_DIR/$QPKG_SERVICE_PROGRAM" "$SYS_INIT_DIR/$QPKG_SERVICE_PROGRAM"
        $CMD_LN -sf "$SYS_INIT_DIR/$QPKG_SERVICE_PROGRAM" "$SYS_STARTUP_DIR/QS${QPKG_RC_NUM}${QPKG_NAME}"
        local shutdown_rc_num="$(printf "%03d" $($CMD_EXPR 1000 - $QPKG_RC_NUM))"
        $CMD_LN -sf "$SYS_INIT_DIR/$QPKG_SERVICE_PROGRAM" "$SYS_SHUTDOWN_DIR/QK${shutdown_rc_num}${QPKG_NAME}"
        $CMD_CHMOD 755 "$SYS_QPKG_DIR/$QPKG_SERVICE_PROGRAM"
    fi
    ...
}
```

Consequences:

- `QPKG_SERVICE_PROGRAM` is a **filename inside the QPKG root** (i.e. a file from `shared/`
  like `MyApp.sh`) — it must exist after extraction or install fails with
  `no such file`.
- Boot: `/etc/rcS.d/QS<RC_NUM><Name>` → `<script> start` during boot;
  `/etc/rcK.d/QK<1000-RC_NUM><Name>` → `<script> stop` at shutdown. So RC_NUM also orders
  shutdown (lower RC_NUM = earlier start, later stop).
- App Center start/stop and enable/disable call the same init link (`start`/`stop`);
  **enable/disable state is only recorded in `/etc/config/qpkg.conf` (`Enable=TRUE/FALSE`)**
  — the script itself must honour it (template `getcfg $QPKG_NAME Enable` check), otherwise
  a “disabled” app still starts on boot.
- On removal QTS runs `.uninstall.sh`, which calls `<script> stop` then `<script> remove`.
- Registration (`register_qpkg` in qinstall.sh) writes the qpkg.conf section:
  `Name/Display_Name/Version/Enable/Date/Install_Path/Config_Path/Shell`
  (`Shell` = URL from `QPKG_WEBUI`; `Alt_Shell` when `QPKG_DISABLE_APPCENTER_UI_SERVICE=1`),
  `Web_Port/Service_Port/Pid_File/Author/RC_Number/Volume_Select/Visible/Force_Visible/
  Distribution_Type/FW_Ver_Min/FW_Ver_Max/Timeout/QPKG_File` etc.

---

## 5. Building in Docker (`openeuler/qdk`) and on Ubuntu

### 5.1 Docker image facts

From [hub.docker.com/r/openeuler/qdk](https://hub.docker.com/r/openeuler/qdk) and the
image Dockerfile (openEuler official images repo — GitHub mirror:
`openeuler-mirror/openeuler-docker-images`, `Others/qdk/2.5.4/24.03-lts-sp4/Dockerfile`):

- Tags: `latest`, `2.5.4-oe2403sp4` (multi-arch **amd64 + arm64**, pushed 2026-12-08),
  `2.5.3-oe2403sp4`, `2.5.0-oe2403sp4`, `2.5.0-oe2403sp3`. Base:
  `openeuler/openeuler:24.03-lts-sp4`.
- Dockerfile (as of v2.5.4): installs `git gcc make wget curl openssl rsync coreutils
  findutils grep sed gawk`; `git clone --depth 1 --branch v2.5.4 https://github.com/qnap-dev/QDK.git`,
  `cd src && make` (builds `qpkg_encrypt`), copies runtime tree to `/usr/share/QDK` incl.
  `bin/*`, writes `/etc/config/qdk.conf` with `QDK_PATH_P=/usr/share`,
  `ENV PATH=$PATH:/usr/share/QDK/bin`, `WORKDIR /workspace`.
- **No ENTRYPOINT/CMD and no USER** → container runs as root; you pass the command.
- Official usage (Hub “Quick reference”):

```sh
docker run --rm -v $(pwd):/workspace openeuler/qdk:2.5.4-oe2403sp4 qbuild
```

- `qbuild --help` works inside the image (per Hub docs). `--create-env` should work
  (pure bash+cp) but is not explicitly documented for the image **[unverified]**.
- Gotchas:
  - Files produced in the mounted volume are **root-owned**; `chown` them in CI afterwards
    (or run with `--user`, but root avoids `/etc/config` write issues at image setup).
  - The image has **no `xz`/`bzip2`/`p7zip` and no python3** by default. Default gzip
    builds (`tar.gz` via coreutils/gzip pulled in by dnf) are fine; `qbuild --bzip2/--7z/
    --xz` and QNAP code signing (python) may fail until you `dnf install` the tools or
    avoid those options. (xz is needed on the *NAS* only for unpacking xz payloads — QDK
    ships its own bundled `xz.tgz` wrapper for that.)
  - Git `safe.directory` warnings if the checkout is uid≠root — harmless, or add
    `git config --global --add safe.directory '*'` before building; note the image itself
    contains a *prebuilt* QDK from source, so qbuild does not need your git repo.
  - Icon expectations (README + dev guide §3): `icons/${QPKG_NAME}.gif` 64×64 (enabled),
    `icons/${QPKG_NAME}_gray.gif` 64×64 (disabled), `icons/${QPKG_NAME}_80.gif` 80×80
    (info dialog). GIF is the guaranteed format (PNG accepted since QDK 2.2.15 changelog).
    Missing icons ⇒ QTS falls back to a generic icon. hooyao ships exactly the three GIFs.

### 5.2 Ubuntu/Debian host install (native runner path)

From `README.md` / dev guide §2 (verbatim):

```sh
wget https://github.com/qnap-dev/QDK/releases/download/v2.5.4/qdk_2.5.4_${platform}.deb
sudo apt install ./qdk_2.5.4_${platform}.deb
```

Release assets verified for tag **v2.5.4**: `QDK_2.5.4.qpkg` (NAS install) +
`qdk_2.5.4_amd64.deb` + `qdk_2.5.4_arm64.deb` + `qdk_2.5.4_armhf.deb`. Older tags v2.5.x
also carry the three debs; `v2.4.0` has **no** deb assets; ≤2.3.x ship only `.qpkg`/`.zip`
(the guidelines page still links 2.3.11/2.3.3 era artifacts). After `apt install`,
`qbuild` is on PATH; it needs standard tools: `bash tar gzip md5sum rsync` (all default on
ubuntu-latest runners). `qbuild` also uses `qpkg_encrypt` (built from `src/`) when
available; without it the QPKG is still valid — the encryption checksum footer is just
skipped (§6).

For GitHub Actions the deb path is the simplest (`ubuntu-latest` + `amd64.deb`); the
docker path (`-e openeuler/qdk`) is useful when you want byte-identical builds to QNAP’s
own toolchain environment.

---

## 6. `qbuild` CLI and the `.qpkg` file format (for CI assertions)

### 6.1 Flags (verified from `shared/bin/qbuild`, `debian/qbuild.1`, dev guide §9)

| Flag / feature | Effect |
|---|---|
| `--create-env NAME` | Scaffold build environment (copies `shared/template/`). |
| `--build-arch ARCH` | Repeatable; build only the listed arch(s); each gets its own qpkg. |
| `--build-number N` | Sets `QPKG_RELEASE`, appended to output filename (`Name_VER-N_arch.qpkg`). |
| `--build-version V` | Overwrites `QPKG_VER` **inside qpkg.cfg** before building. |
| `--gzip` / `--bzip2` / `--7zip` / `--xz` (+`--xz {amd64\|armhf}` selects bundled xz wrapper arch) | Data compression (default gzip). |
| `--build-dir DIR` | Output directory (default `./build`). |
| `--allow-no-volume` | Allow building without volume-mount assumption (mirrors `QDK_ALLOW_NO_VOLUME`). |
| `-s/--section NAME` | Apply named sections from `~/.qdkrc` (`QDK_*` build variables: `QDK_DATA_DIR_*`, `QDK_PRE_BUILD`, `QDK_POST_BUILD`, `QDK_BUILD_MODEL`, `QDK_QPKG_FILE`, …; dev guide §10–11). |

`QPKG_VER` in qpkg.cfg is auto-rewritten if it exceeds 10 chars (§2.2). Output sidecar:
`<file>.qpkg.md5` (since 2.2.15 changelog), qpkg files chmod 644.

### 6.2 `.qpkg` internal structure (`add_qpkg_header`, `create_control_package`,
### `create_data_package`, `add_qdk_area`, `add_qpkg_tail`, `add_qpkg_encryption`)

A `.qpkg` is a self-extracting POSIX shell script; layout:

1. **Header script** (~few KB): embeds `QPKG_NAME/VER`, the per-arch `arch_ok()` check
   (`uname -m` + `/etc/platform.conf` Platform reject lists), extracts the rest of itself:
   `dd if="${0}" bs=$script_len skip=1 | tar -xO | tar -xzv -C $_EXTRACT_DIR` — first
   control `config.tar.gz`, then data payload.
2. **`config.tar.gz`** — control files: `qinstall.sh`, `qpkg.cfg`, `package_routines`,
   `md5sum`, `built_version`/`built_info`, files listed in `QPKG_CONFIG`, `Packages.gz`.
3. **Data payload** — `data.tar.gz|bz2|7z|xz` containing `${QPKG_NAME}.<arch>.tar.gz`
   members (one per built arch) + shared payload; extracted flat into `$SYS_QPKG_DIR`.
4. **Extra area** (`extra.tar`) if `QDK_EXTRA_FILE` set.
5. **QDK area** — tagged items: signature (type 1), code-signing (type 2), EOF marker (type 0).
6. **100-byte tail** — verbatim `add_qpkg_tail`:

```sh
local space_50="                    ..."   # 50 spaces
local flag="QNAPQPKG "
# fields, each pad_field to width: model(10) spaces(50) name(20, truncated) version(10) flag(10)
printf "${_QPKG_MODEL}${space_50}${_QPKG_NAME}${_QPKG_VERSION}${flag}" >> $QDK_QPKG_FILE
```

7. **Encryption checksum** (`add_qpkg_encryption`): `/sbin/qpkg --encrypt` on NAS, else the
   bundled `qpkg_encrypt` binary appends a checksum block (present in deb/docker builds).

**CI assertions that are cheap and stable:**

- `test -s build/MyQPKG_*.qpkg` and `head -n1` shows a `#!/bin/sh`-style script header.
- `tail -c 100 build/*.qpkg` — last 100 bytes: bytes 1–10 model (spaces for generic),
  11–60 spaces, **61–80 = QPKG_NAME (padded)**, **81–90 = QPKG_VER (padded)**, 91–100 flag
  beginning `QNAPQPKG` — assert name/version fields match your expectations (this is why
  the ≤20-char name and ≤10-char version limits exist).
- `openssl dgst -md5` / `md5sum -c` against the generated `.qpkg.md5`.
- Manual structural check: `dd if=x.qpkg bs=1 skip=$(script header size) | tar tzf -`
  lists the control tar (`qinstall.sh qpkg.cfg package_routines ...`) — handy when
  debugging; for CI, install-time smoke test (`qinstall.sh` can’t be faked headlessly, but
  `qbuild` prints warnings and the exit code covers failures; `err_msg` ⇒ non-zero exit).

---

## 7. Unsigned QPKGs, App Center settings, updates

### 7.1 Signature enforcement

Since QTS 4.3.5-ish QTS verifies a QNAP digital signature on install. Community QPKGs are
unsigned → install is blocked unless the App Center option
**“Allow installation of applications without a valid digital signature”** is enabled.
The option label is quoted verbatim from OneCDOnly’s gist (tested QTS 5.0.1.2277):
<https://gist.github.com/OneCDOnly/c264d33e054ef75b04a6d892aabb8abd> — “allows user to
install and run this QPKG with the ‘Allow installation of applications without a valid
digital signature’ App Center option unticked”.

- **UI path (QTS 5.x / 6.x)**: App Center → gear/settings icon → this checkbox. The exact
  wording/position could not be captured from QNAP’s own pages (SPA pages render empty to
  fetchers; docs.qnap.com has the topics
  [App Center Settings (QTS 5.0.x)](https://docs.qnap.com/operating-system/qts/5.0.x/en-us/app-center-settings-8C55F8A1.html),
  [Enabling Installation of Apps without Digital Signatures (QuTS hero 5.0.x)](https://docs.qnap.com/operating-system/quts-hero/5.0.x/en-us/enabling-installation-of-apps-without-digital-signatures-FF49B7EE.html)
  and an equivalent h6.0.x topic; bodies are JS-rendered behind a huge ToC so the step
  text is **[unverified]** here). QTS 6.0.x keeps the same feature (docs.qnap.com
  qts/6.0.x App Center Settings).
- **CLI**: no supported `getcfg AllowUnsignedApp` toggle was found in QDK or docs — treat
  `getcfg ... AllowUnsignedApp` as **[unverified]** (the flag exists in some `QTS`
  builds’ `/etc/config/uLinux.conf [Apps]` or qpkg.conf depending on version; not
  documented). Documented community workaround for fully unattended installs: insert a
  QNAP cert into the SQLite DB **`/etc/config/nas_sign_qpkg.db`** (OneCDOnly gist above —
  `INSERT INTO Certificate (type,QpkgName,Cert,DigitalSignature) VALUES ('qpkg','<Name>',…)`
  using QNAP’s shared cert block; requires `sqlite3` from opkg).
- QDK packages do **not** need any extra qpkg.cfg key to run unsigned; `QNAP_CODE_SIGNING`
  is only for QNAP-internal signing.

### 7.2 Manual installation flow

App Center → “Install Manually” → upload `.qpkg`
(docs.qnap.com QTS 5.0.x / QuTS hero h6.0.x “Installing an app manually” topics; hooyao’s
summary: “Via App Center > Install Manually → upload the .qpkg file”). SSH alternative:
just run `./MyQPKG_0.1.qpkg` as admin — same installer App Center invokes.

### 7.3 Updates of manually installed QPKGs

- App Center offers updates only for apps whose metadata/version come from the **QNAP
  catalog (PGM XML)**. The qpkg.cfg key `QPKG_DISTRIBUTION_TYPE` (template §1.1) exists
  precisely for this: `0` = updates published via PGM XML, `1` = not published. A manually
  installed community QPKG with no catalog entry is **not auto-updated**; “Check for
  updates” ignores it, and re-installing the newer `.qpkg` manually is the documented
  upgrade path (upgrade = over-install, §4.1).
- Community feeds: QTS can add “third-party app providers”/custom update servers in newer
  App Center versions; that still requires a provider XML listing your package.
  **[unverified]** details (couldn’t fetch QNAP page bodies).

---

## 8. Kernel-module QPKGs (this project’s archetype)

### 8.1 No kernel-dependency support

`QPKG_KERNEL_DEP` does not exist in QDK (grepped `qbuild`, `qinstall.sh`, templates, dev
guide). Consequence: **you must handle kernel compatibility yourself** — modules are
`vermagic`-bound to the exact `uname -r` the NAS runs, and QTS upgrades change kernels
while your QPKG happily stays “installed”. Practical consequences seen in the wild:

- Build per-kernel `.ko`s and/or verify at install: `uname -r` vs module vermagic;
  `insmod` failure ⇒ log + continue (hooyao logs `dmesg | tail -20` and exits 0 rather
  than bricking install).
- **`/lib/modules/$(uname -r)` is typically read-only** on QNAP (squashfs root). hooyao:
  “NOTE: /lib/modules is often read-only on QNAP systems — We keep the driver in QPKG
  directory and load from there”. So: `insmod /share/.../.qpkg/<Name>/r8152.ko`
  (absolute path), not `modprobe` from the module tree; `depmod -a || true` only to
  refresh deps.
- Replace the stock module: `rmmod` the loaded one first, `insmod` yours, verify with
  **srcversion comparison** (hooyao compares `/sys/module/r8152/srcversion` against
  `strings <file.ko> | grep srcversion` — module *size* comparisons are unreliable).
- Boot persistence: the QPKG service script’s `start` (rcS link, §4.4) already gives you
  a boot hook that survives upgrades — that is the cleanest auto-load mechanism; hooyao
  additionally patches `/etc/rc.local` / `/etc/config/autorun.conf` as belt-and-braces.
- On uninstall: restore the stock module. hooyao backs up
  `/lib/modules/.../r8152.ko` (timestamped copy) in `pkg_pre_install` and restores the
  newest backup in `PKG_MAIN_REMOVE`, then `depmod -a` + `modprobe r8152` in
  `PKG_POST_REMOVE`.
- udev: QTS runs udev; community packages mostly avoid shipping custom udev rules because
  `/etc/udev` lives on the read-only root; interface naming then follows the kernel’s own
  rules. (If you need renaming, do it from the service script after `insmod`.)

### 8.2 Real-world examples (fetched)

1. **hooyao/qnap-rtl8159-driver** — <https://github.com/hooyao/qnap-rtl8159-driver> —
   Realtek RTL8152/3/6/7/9 USB Ethernet driver QPKG, Docker-based build + GitHub Actions,
   pure QDK layout (`qpkg/RTL8159_Driver/{qpkg.cfg,package_routines,shared/,icons/}`).
   Key facts quoted in this doc: qpkg.cfg (§ below), service script (`insmod` from QPKG
   root, `stop` deliberately **keeps the driver loaded** to avoid killing the network),
   package_routines (backup/reload/verify/restore cycle; auto-load fallbacks), and
   `build_qpkg.sh` (CI packaging: copy `r8152.ko` into `x86_64/` arch dir → `qbuild` →
   pick up `build/*.qpkg`, rename `<Name>_<VER>_x86_64.qpkg`, `dos2unix` first). Their
   qpkg.cfg (current): `QPKG_NAME="RTL8159_Driver"`,
   `QPKG_DISPLAY_NAME="Realtek USB Ethernet Driver (RTL8152/8153/8156/8157/8159)"`,
   `QPKG_VER="2.21.4"`, `QPKG_RC_NUM="101"`, `QPKG_SERVICE_PROGRAM="RTL8159_Driver.sh"`,
   `QTS_MINI_VERSION="4.2.0"`, `QTS_MAX_VERSION="9.9.9"`, `QPKG_VOLUME_SELECT="0"`,
   `QPKG_WEBUI="/"`. This is the closest published analogue to qnap-realtek-usb-nic.
2. **myqnap.org USB serial drivers QPKG** —
   <https://www.myqnap.org/product/usb-serial-drivers/> (+ arm64/kernel-5.10 variants) —
   ships a bundle of USB-serial `.ko` (ch341, cp210x, ftdi_sio variants…) compiled from
   QNAP GPL sources, installed via QPKG; forum thread
   [forum.qnap.com t=150684](https://forum.qnap.com/viewtopic.php?t=150684) lists the
   modules it loads on QTS 5.0 (kernel 5.10). Closed source but validates the
   “load-from-QPKG-dir” approach and per-kernel builds.
3. **Totem974/qnap-ch341-infosec-ups** —
   <https://github.com/Totem974/qnap-ch341-infosec-ups> — minimal pattern for the *no-QPKG*
   route: vanilla-built `ch341.ko` + `autorun.sh` (the QNAP boot script users run once) —
   useful contrast: autorun.sh survives as the old-school boot hook but has no upgrade
   story; a QPKG’s rcS link (or `.qpkg` itself, which is chmod’ed 755) replaces it.
4. Guides: RikshaDriver gist “Compiling Realtek RTL8152/8156/8157 drivers for QNAP NAS”
   (<https://gist.github.com/RikshaDriver/0388ba3f38f89eb975ebb0b915860ec2>, updated
   2025-02) and <https://www.qnaputilities.com/howto-bucketvs-kernel.html> (build CH341
   against the *running* kernel using QNAP’s Bucket IDE kernel workshop) — both confirm:
   you need matching kernel headers/GPL source per firmware version; kernel.org vanilla
   often works for simple drivers (Totem974).

---

## 9. Recommendations distilled for qnap-realtek-usb-nic CI (non-authoritative)

- Package layout: QDK template tree; `.ko`s under `x86_64/` and `arm_64/` (add
  `arm-x41/` only if you build 32-bit armv7); service script `shared/<Name>.sh` that
  `getcfg`s `Install_Path`, honours `Enable`, insmods from QPKG root, and keeps the driver
  loaded on `stop`.
- One qpkg per arch (default qbuild behavior) with short `QPKG_VER` (≤10 chars, e.g.
  driver version) and `--build-number $GITHUB_RUN_NUMBER` for traceability; per-kernel
  compatibility handled at install time (warn + fall back to stock module rather than
  failing install).
- Build host: `ubuntu-latest` + `qdk_2.5.4_amd64.deb` (simplest) or
  `docker run --rm -v $PWD:/workspace openeuler/qdk:2.5.4-oe2403sp4 qbuild` (reproducible);
  chown artifacts afterwards in the docker path.
- CI asserts: expected filename `Name_<VER>[-<N>]_<arch>.qpkg`, non-empty, md5 sidecar
  matches, `tail -c 100` fields (name@61-80, version@81-90, `QNAPQPKG` at 91).
- README for users: App Center → Manual install; if blocked, enable “Allow installation of
  applications without a valid digital signature” in App Center settings (path per QTS
  docs pages above); expect to re-install manually after newer driver releases
  (no App Center auto-update for catalog-less packages).

## 10. Open items / unverified

- Exact QTS 5.x/6.x click-path text for the unsigned-apps checkbox (docs pages are
  JS-rendered; labels corroborated only by OneCDOnly’s gist wording).
- Whether any QTS build exposes that checkbox as a gettable config key (`AllowUnsignedApp`
  seen only in forum lore, not docs).
- `QPKG_SHARE_DIR`-style runtime env vars: exist in QSDK-era docs/forums, referenced
  nowhere in QDK 2.5.4 sources — don’t rely on them.
- `openeuler/qdk` `--create-env` behaviour inside the container (not exercised; should be
  equivalent to host QDK).
- The QNAP “Guidelines” page itself contains no API beyond the QDK README content (its
  body = Description/License/Installation/Documents/Downloads/History; the deep technical
  content lives in `docs/QDK-Developer-Guide.md` in the repo, which supersedes the old
  QDK_2.0.pdf).
