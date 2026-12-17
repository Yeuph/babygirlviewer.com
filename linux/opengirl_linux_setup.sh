#!/usr/bin/env bash
# opengirl_linux_setup.sh - install OpenGirl (the Windows build) under Wine on Ubuntu or Linux Mint.
#
#   bash opengirl_linux_setup.sh                asks once before running any sudo command
#   bash opengirl_linux_setup.sh --yes          unattended: runs the listed sudo commands without asking
#   bash opengirl_linux_setup.sh --check        changes nothing: checks this PC and the download, lists the steps
#   bash opengirl_linux_setup.sh --version TAG  installs release TAG (like v0.7.0-alpha), not the current one
#
# Supported: Ubuntu 22.04 / 24.04 and Linux Mint 21 / 22 on a 64-bit PC, with an NVIDIA card on the
# proprietary NVIDIA driver (the setup OpenGirl is tested on). Run it as your normal user, from a terminal
# inside your desktop session. Safe to run again: every step checks first and skips what is already done.
# To update OpenGirl, run it again: it installs the current release over yours and keeps your settings.
#
# What it does: checks the GPU (Vulkan), installs Wine Staging 10.19 from WineHQ's own repository and holds
# it there, makes a separate Wine folder (~/.opengirl-wine), downloads the current OpenGirl Setup, checks its
# SHA-256 against opengirlviewer.com AND GitHub, runs it, and adds a menu entry.

set -Eeuo pipefail

WINE_BASE_VER="10.19"                      # the Wine build OpenGirl is tested on
WINE_DIR=/opt/wine-staging
WINE="$WINE_DIR/bin/wine"
WINESERVER="$WINE_DIR/bin/wineserver"
WINEHQ_KEY_URL=https://dl.winehq.org/wine-builds/winehq.key
WINEHQ_KEY_SHA256=d965d646defe94b3dfba6d5b4406900ac6c81065428bf9d9303ad7a72ee8d1b8
WINEHQ_KEY_FPR=D43F640145369C51D786DDEA76F1A20FF987672F
WINEHQ_KEYRING=/etc/apt/keyrings/winehq-archive.key
APT_SOURCES=(/etc/apt/sources.list /etc/apt/sources.list.d/)
OS_RELEASE=/etc/os-release
PCI_DEVICES=/sys/bus/pci/devices
LATEST_URL=https://opengirlviewer.com/get/latest.txt
GH_RELEASES_API=https://api.github.com/repos/opengirlviewer/releases/releases
RELEASE_URL_PREFIX=https://github.com/opengirlviewer/releases/releases/download/
SETUP_NAME_PREFIX=OpenGirl-Setup-
SUPPORT=support@opengirlviewer.com
MIN_VRAM_MIB=6144
MIN_FREE_KIB=$((5 * 1024 * 1024))
APT_LOCK_WAIT=(-o DPkg::Lock::Timeout=300)

# A Wine folder made under the old name (Babygirl, before 2026-12-16) is used as it is.
if [ ! -e "$HOME/.opengirl-wine" ] && [ -d "$HOME/.babygirl-wine" ]; then
  OG_HOME="$HOME/.babygirl-wine"
else
  OG_HOME="$HOME/.opengirl-wine"
fi
PFX="$OG_HOME/prefix"
LOGDIR="$OG_HOME/logs"
DLDIR="$OG_HOME/downloads"
RUNNER="$OG_HOME/opengirl.sh"
OLD_RUNNER="$OG_HOME/babygirl.sh"
MARKER="$OG_HOME/installed.txt"
APPS_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
DESKTOP_FILE="$APPS_DIR/opengirl-wine.desktop"
OLD_DESKTOP_FILE="$APPS_DIR/babygirl-wine.desktop"
# Wine overrides, for Setup and for OpenGirl alike: no Mono / Gecko prompts (OpenGirl needs neither), and
# winemenubuilder off, so Windows shortcuts and file types never turn into extra Linux menu entries.
WINE_OVR="mscoree,mshtml=;winemenubuilder.exe=d"

YES=0
CHECK=0
WANT_VER=""
LOG=""
TMP=""

say()  { printf '%s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*"; }
stop() {
  local code=$1; shift
  printf '\nSTOP: %s\n' "$*" >&2
  if [ -n "$LOG" ]; then printf 'Setup log: %s\n' "$LOG" >&2; fi
  exit "$code"
}
# shellcheck disable=SC2329  # on_err and cleanup run from the traps set below
on_err() { stop 1 "unexpected error (line $1, exit $2). Nothing after this step was done."; }
# shellcheck disable=SC2329
cleanup() { if [ -n "$TMP" ]; then rm -rf -- "$TMP"; fi; return 0; }

usage() {
  if [ -f "$0" ]; then
    awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$0"
  else
    say "Options: --yes, --check, --version TAG, --help (see the top of the script)."
  fi
}

while [ $# -gt 0 ]; do
  case "$1" in
    --yes|-y) YES=1 ;;
    --check) CHECK=1 ;;
    --version)
      [ $# -ge 2 ] || { say "--version needs a release tag, like: --version v0.7.0-alpha"; exit 1; }
      WANT_VER=$2; shift ;;
    --version=*) WANT_VER=${1#--version=} ;;
    -h|--help) usage; exit 0 ;;
    *) say "Unknown option: $1 (use --help)"; exit 1 ;;
  esac
  shift
done
if [ -n "$WANT_VER" ] && ! [[ "$WANT_VER" =~ ^v[0-9A-Za-z._-]+$ ]]; then
  say "Not a release tag: $WANT_VER (expected something like v0.7.0-alpha)"; exit 1
fi

# ---------- checks that need nothing installed ----------
[ "$(uname -m)" = "x86_64" ] || stop 2 "OpenGirl needs a 64-bit PC (x86_64); this one is $(uname -m)."
[ "$(id -u)" -ne 0 ] || stop 1 "Run this as your normal user, not as root or with sudo. It asks for sudo itself."

if [ "$CHECK" -eq 0 ]; then
  mkdir -p "$LOGDIR"
  LOG="$LOGDIR/setup-$(date +%Y%m%d-%H%M%S).log"
  exec > >(tee -a "$LOG") 2>&1
fi
trap 'on_err $LINENO $?' ERR
TMP=$(mktemp -d)
trap cleanup EXIT

SELF_SHA="(piped)"
if [ -f "$0" ]; then SELF_SHA=$(sha256sum "$0" | cut -c1-8); fi
say "OpenGirl Linux setup (script sha256 $SELF_SHA), $(date '+%F %T %Z')"
if [ -n "$LOG" ]; then say "Log: $LOG"; else say "--check: nothing on this PC will be changed."; fi

[ -r "$OS_RELEASE" ] || stop 2 "Can't tell which Linux this is ($OS_RELEASE missing). Not supported yet."
# shellcheck source=/dev/null
. "$OS_RELEASE"
OS_ID=${ID:-}; OS_VER=${VERSION_ID:-}; OS_NAME=${PRETTY_NAME:-$OS_ID $OS_VER}
case "$OS_ID:$OS_VER" in
  ubuntu:22.04)                     CODENAME=jammy ;;
  ubuntu:24.04)                     CODENAME=noble ;;
  linuxmint:21|linuxmint:21.*)      CODENAME=jammy ;;
  linuxmint:22|linuxmint:22.*)      CODENAME=noble ;;
  *) stop 2 "$OS_NAME is not supported yet. Supported: Ubuntu 22.04 / 24.04, Linux Mint 21 / 22." ;;
esac
if [ -n "${UBUNTU_CODENAME:-}" ] && [ "$UBUNTU_CODENAME" != "$CODENAME" ]; then
  stop 2 "$OS_NAME reports Ubuntu base '$UBUNTU_CODENAME', expected '$CODENAME'. Not supported yet."
fi
WINE_PKG_VER="${WINE_BASE_VER}~${CODENAME}-1"
say "System: $OS_NAME (Ubuntu base $CODENAME)"

ME=$(id -un)
if LC_ALL=C grep -q '[^ -~]' <<< "$HOME$ME"; then
  stop 1 "Your user name or home folder ($ME, $HOME) uses non-English letters. OpenGirl can't run from such a folder yet."
fi
case "$HOME" in *" "*) stop 1 "Your home folder path has a space in it ($HOME). Not supported yet." ;; esac

[ -n "${DISPLAY:-}" ] || stop 1 "No desktop session found (DISPLAY is not set). Open a terminal on your desktop and run this there, not over ssh."

FREE_KIB=$(df -Pk "$HOME" | awk 'NR==2 {print $4}')
if [ -n "$FREE_KIB" ] && [ "$FREE_KIB" -lt "$MIN_FREE_KIB" ]; then
  warn "only $((FREE_KIB / 1024)) MB free in $HOME. Wine + OpenGirl need about 2 GB, and OpenGirl's cache grows to a few GB."
fi
if [ "$OG_HOME" != "$HOME/.opengirl-wine" ]; then
  say "Using the Wine folder made under OpenGirl's old name: $OG_HOME"
fi

# ---------- helpers ----------
pkg_ver() { { dpkg-query -W -f='${Status} ${Version}\n' "$1" 2>/dev/null || true; } | awk '$3 == "installed" {print $4}'; }
q() { printf '%q ' "$@"; }

# The viewer (or the one from before the rename) running as this user, under Wine.
viewer_running() {
  command -v pgrep >/dev/null || return 1
  pgrep -u "$(id -u)" -f '(opengirl|babygirl)\.exe' >/dev/null
}

# Where Setup put OpenGirl: its own folder, or the folder of an install made under the old name (same AppId).
find_appdir() {
  local d
  for d in "$PFX"/drive_c/users/*/AppData/Local/Programs/OpenGirl "$PFX"/drive_c/users/*/AppData/Local/Programs/Babygirl; do
    if [ -f "$d/opengirl.exe" ]; then printf '%s\n' "$d"; return 0; fi
  done
  return 1
}

# The "sha256:..." GitHub lists for the asset whose download URL is $2, from the release JSON $1 (empty if none).
gh_digest() {
  printf '%s' "$1" | tr '\n' ' ' | sed -e 's/,[[:space:]]*"/\n"/g' -e 's/{[[:space:]]*"/\n"/g' | awk -v want="$2" '
    /^"url":[[:space:]]*"https:\/\/api\.github\.com\/.*\/releases\/assets\// { dg = "" }
    /^"digest":/ { dg = $0; sub(/^"digest":[[:space:]]*"?/, "", dg); sub(/"?[[:space:]]*}*[[:space:]]*$/, "", dg) }
    /^"browser_download_url":/ { u = $0; sub(/^"browser_download_url":[[:space:]]*"/, "", u); sub(/".*$/, "", u)
                                 if (u == want && found == "") found = dg }
    END { print found }'
}

# Sets REL_VER, REL_URL, REL_SHA: the current release (site + GitHub must agree), or --version's (GitHub only).
resolve_release() {
  local latest json dg
  if [ -n "$WANT_VER" ]; then
    REL_VER=$WANT_VER
    REL_URL="$RELEASE_URL_PREFIX$REL_VER/$SETUP_NAME_PREFIX$REL_VER.exe"
    json=$(curl -fsSL --retry 3 -H 'Accept: application/vnd.github+json' "$GH_RELEASES_API/tags/$REL_VER") \
      || stop 4 "GitHub has no release $REL_VER, or could not be reached. Nothing was installed."
    dg=$(gh_digest "$json" "$REL_URL")
    REL_SHA=${dg#sha256:}
    [[ "$dg" == sha256:* && "$REL_SHA" =~ ^[0-9a-f]{64}$ ]] \
      || stop 4 "GitHub's release $REL_VER has no $SETUP_NAME_PREFIX$REL_VER.exe with a SHA-256. Nothing was installed."
    say "  Release $REL_VER (asked for with --version; its SHA-256 comes from GitHub only): $REL_SHA"
    return 0
  fi
  latest=$(curl -fsSL --retry 3 "$LATEST_URL") \
    || stop 4 "Could not reach $LATEST_URL. Check your internet connection and try again."
  REL_VER=$(printf '%s\n' "$latest" | awk '$1 == "version" {print $2; exit}')
  REL_URL=$(printf '%s\n' "$latest" | awk '$1 == "url" {print $2; exit}')
  REL_SHA=$(printf '%s\n' "$latest" | awk '$1 == "sha256" {print tolower($2); exit}')
  [[ "$REL_VER" =~ ^v[0-9A-Za-z._-]+$ ]] || stop 4 "$LATEST_URL has no valid version line."
  [[ "$REL_SHA" =~ ^[0-9a-f]{64}$ ]] || stop 4 "$LATEST_URL has no valid sha256 line."
  [ "$REL_URL" = "$RELEASE_URL_PREFIX$REL_VER/$SETUP_NAME_PREFIX$REL_VER.exe" ] \
    || stop 4 "$LATEST_URL names an unexpected download ($REL_URL). Nothing was installed."
  say "  Current release: $REL_VER"
  json=$(curl -fsSL --retry 3 -H 'Accept: application/vnd.github+json' "$GH_RELEASES_API?per_page=5") \
    || stop 4 "Could not reach GitHub to cross-check the Setup's hash. Try again later. Nothing was installed."
  dg=$(gh_digest "$json" "$REL_URL")
  [ -n "$dg" ] || stop 4 "GitHub has no file $REL_URL (or no hash for it). Nothing was installed."
  [ "$dg" = "sha256:$REL_SHA" ] \
    || stop 4 "Hash mismatch: opengirlviewer.com says $REL_SHA, GitHub says ${dg#sha256:}. The site is out of date. Nothing was installed; please tell us ($SUPPORT)."
  say "  Hash agrees on opengirlviewer.com and GitHub: $REL_SHA"
}

gpu_check() {
  local nvidia_hw=0 d vk_out devices t n dv nv_ok="" other_gpu="" vram=""
  for d in "$PCI_DEVICES"/*; do
    if [ -r "$d/vendor" ] && [ -r "$d/class" ] && [ "$(cat "$d/vendor")" = "0x10de" ] \
       && [[ "$(cat "$d/class")" == 0x03* ]]; then
      nvidia_hw=1
    fi
  done
  vk_out=$(vulkaninfo --summary 2>&1 || true)
  devices=$(printf '%s\n' "$vk_out" | awk '
    $1 == "deviceType" { t = $3 }
    $1 == "deviceName" { n = $0; sub(/^[^=]*= */, "", n) }
    $1 == "driverName" { d = $0; sub(/^[^=]*= */, "", d); print t "|" n "|" d }' | awk '!seen[$0]++')
  while IFS='|' read -r t n dv; do
    [ -n "$t" ] || continue
    say "  Vulkan device: $n (driver $dv, ${t#PHYSICAL_DEVICE_TYPE_})"
    case "$t" in
      *DISCRETE_GPU|*INTEGRATED_GPU|*VIRTUAL_GPU)
        if [ "$dv" = "NVIDIA" ]; then nv_ok="$n"; else other_gpu="$n ($dv)"; fi ;;
    esac
  done <<< "$devices"

  if [ -n "$nv_ok" ]; then
    say "  OK: $nv_ok on the NVIDIA driver."
  elif [ "$nvidia_hw" -eq 1 ]; then
    stop 3 "This PC has an NVIDIA card, but the NVIDIA driver's Vulkan isn't working. Install the proprietary NVIDIA driver (Linux Mint: Driver Manager; Ubuntu: Software & Updates > Additional Drivers), restart the PC, then run this again."
  elif [ -n "$other_gpu" ]; then
    warn "OpenGirl is only tested on NVIDIA cards with the proprietary NVIDIA driver. Continuing on $other_gpu; it may not work."
  else
    stop 3 "No graphics card with Vulkan was found (only a software renderer, or none). OpenGirl needs one; it is tested on NVIDIA cards with the proprietary NVIDIA driver (Linux Mint: Driver Manager; Ubuntu: Additional Drivers)."
  fi

  if command -v nvidia-smi >/dev/null; then
    vram=$(nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits 2>/dev/null | tr -dc '0-9\n' | sort -n | tail -n 1 || true)
  fi
  if [[ "$vram" =~ ^[0-9]+$ ]]; then
    say "  Video memory: $vram MiB"
    if [ "$vram" -lt "$MIN_VRAM_MIB" ]; then
      warn "your card has less than 6 GB of video memory. OpenGirl will run, but busy places may be slow or blurry."
    fi
  else
    say "  Video memory: unknown (no nvidia-smi)"
  fi
}

# ---------- work out which sudo commands are needed ----------
PLAN1=(); PLAN2=(); NOTES=()

NEED_TOOLS=()
for p in vulkan-tools curl ca-certificates; do
  [ -n "$(pkg_ver "$p")" ] || NEED_TOOLS+=("$p")
done
if [ ${#NEED_TOOLS[@]} -gt 0 ]; then
  PLAN1+=("$(q apt-get "${APT_LOCK_WAIT[@]}" update)")
  PLAN1+=("$(q apt-get "${APT_LOCK_WAIT[@]}" install -y "${NEED_TOOLS[@]}")")
fi

WINE_PKGS=(winehq-staging wine-staging wine-staging-amd64 wine-staging-i386:i386)
NEED_WINE=0
for p in "${WINE_PKGS[@]}"; do
  [ "$(pkg_ver "$p")" = "$WINE_PKG_VER" ] || NEED_WINE=1
done

NEED_KEY=0; NEED_SRC=0
SRC_FILE="/etc/apt/sources.list.d/winehq-$CODENAME.sources"
if [ "$NEED_WINE" -eq 1 ]; then
  if ! grep -qx i386 <<< "$(dpkg --print-foreign-architectures)"; then
    PLAN2+=("$(q dpkg --add-architecture i386)")
  fi
  if grep -rqs 'dl\.winehq\.org' "${APT_SOURCES[@]}"; then
    NOTES+=("WineHQ's repository is already set up on this PC; using it as it is.")
  else
    NEED_SRC=1
    if [ ! -f "$WINEHQ_KEYRING" ] || [ "$(sha256sum "$WINEHQ_KEYRING" | cut -d' ' -f1)" != "$WINEHQ_KEY_SHA256" ]; then
      NEED_KEY=1
      NOTES+=("Before the key step: download $WINEHQ_KEY_URL (as you, not sudo) and check it is WineHQ's key ($WINEHQ_KEY_FPR).")
      PLAN2+=("$(q install -D -m 644 "$TMP/winehq.key" "$WINEHQ_KEYRING")")
    fi
    PLAN2+=("$(q install -D -m 644 "$TMP/winehq-$CODENAME.sources" "$SRC_FILE")")
  fi
  PLAN2+=("$(q apt-get "${APT_LOCK_WAIT[@]}" update)")
  INSTALL_ARGS=()
  for p in "${WINE_PKGS[@]}"; do INSTALL_ARGS+=("$p=$WINE_PKG_VER"); done
  PLAN2+=("$(q apt-get "${APT_LOCK_WAIT[@]}" install -y --install-recommends --allow-downgrades "${INSTALL_ARGS[@]}")")
  OTHER_WINE=()
  for p in wine wine64 wine32 wine-stable winehq-stable wine-devel winehq-devel; do
    v=$(pkg_ver "$p"); [ -z "$v" ] || OTHER_WINE+=("$p $v")
  done
  for p in winehq-staging wine-staging; do
    v=$(pkg_ver "$p"); [ -z "$v" ] || [ "$v" = "$WINE_PKG_VER" ] || OTHER_WINE+=("$p $v")
  done
  if [ ${#OTHER_WINE[@]} -gt 0 ]; then
    NOTES+=("This REPLACES the Wine already on this PC (${OTHER_WINE[*]}) with Wine Staging $WINE_BASE_VER.")
  fi
fi

HELD=$(apt-mark showhold 2>/dev/null || true)
NEED_HOLD=0
for p in "${WINE_PKGS[@]}"; do
  grep -qxE "${p%%:*}(:i386)?" <<< "$HELD" || NEED_HOLD=1
done
if [ "$NEED_HOLD" -eq 1 ]; then
  PLAN2+=("$(q apt-mark hold "${WINE_PKGS[@]}")")
  NOTES+=("Wine is held at $WINE_BASE_VER so system updates don't move it to an untested version. Undo: sudo apt-mark unhold ${WINE_PKGS[*]}")
fi

TOTAL=$(( ${#PLAN1[@]} + ${#PLAN2[@]} ))
if [ "$TOTAL" -gt 0 ]; then
  say ""
  if [ "$CHECK" -eq 1 ]; then say "These commands would need sudo (admin rights):"; else say "These commands need sudo (admin rights):"; fi
  n=0
  for c in "${PLAN1[@]}"; do n=$((n + 1)); say "  $n. sudo $c"; done
  if [ ${#PLAN1[@]} -gt 0 ]; then say "     (then: check the graphics card; stop here if it can't run OpenGirl)"; fi
  for c in "${PLAN2[@]}"; do n=$((n + 1)); say "  $n. sudo $c"; done
  for t in "${NOTES[@]}"; do say "  Note: $t"; done
else
  for t in "${NOTES[@]}"; do say "Note: $t"; done
fi

# ---------- --check: report the rest read-only, then stop ----------
if [ "$CHECK" -eq 1 ]; then
  if [ "$TOTAL" -gt 0 ] && ! command -v sudo >/dev/null; then warn "sudo is not installed, and those steps need it."; fi
  say ""
  say "== Graphics card"
  if command -v vulkaninfo >/dev/null; then gpu_check; else say "  Not checked yet: vulkan-tools is not installed (step 1 installs it)."; fi
  say ""
  say "== Wine"
  if [ -x "$WINE" ]; then say "  Found: $("$WINE" --version 2>/dev/null || true) (wanted: wine-$WINE_BASE_VER (Staging))"; else say "  Not installed yet."; fi
  if [ -f "$PFX/system.reg" ]; then say "  Wine folder: $PFX"; else say "  Wine folder $PFX: not made yet."; fi
  say ""
  say "== OpenGirl"
  if command -v curl >/dev/null; then
    resolve_release
    APPDIR=$(find_appdir || true)
    if [ -n "$APPDIR" ] && [ -f "$MARKER" ] && [ "$(cat "$MARKER")" = "$REL_VER $REL_SHA" ]; then
      say "  $REL_VER is already installed in $APPDIR"
    elif [ -n "$APPDIR" ]; then
      say "  Installed now: $(cut -d' ' -f1 "$MARKER" 2>/dev/null || echo unknown version) in $APPDIR; would install $REL_VER over it."
    else
      say "  Not installed yet; would install $REL_VER."
    fi
  else
    say "  Not checked yet: curl is not installed (step 1 installs it)."
  fi
  if viewer_running; then say "  OpenGirl is running now: quit it (Esc three times) before you install."; fi
  say ""
  say "CHECK DONE: nothing was changed. Run again without --check to install."
  exit 0
fi

if [ "$TOTAL" -gt 0 ]; then
  command -v sudo >/dev/null || stop 1 "sudo is not installed, and these steps need it. Install sudo or ask your administrator."
  if [ "$YES" -eq 1 ]; then
    say "--yes given: running them now."
  else
    [ -r /dev/tty ] || stop 1 "No terminal to ask in. Run this in a terminal, or add --yes."
    printf 'Run them with sudo? [y/N] '
    read -r ANSWER < /dev/tty || ANSWER=""
    case "$ANSWER" in y|Y|yes|YES|Yes) ;; *) stop 1 "Nothing was changed (you answered '$ANSWER')." ;; esac
  fi
fi

run_sudo() { say "+ sudo $1"; eval "sudo $1"; }

# ---------- step 1: tools, then the graphics card ----------
for c in "${PLAN1[@]}"; do run_sudo "$c"; done

say ""
say "== Graphics card"
gpu_check

# ---------- step 2: Wine ----------
say ""
say "== Wine Staging $WINE_BASE_VER"
if [ "$NEED_KEY" -eq 1 ]; then
  curl -fsSL --retry 3 -o "$TMP/winehq.key" "$WINEHQ_KEY_URL"
  KEY_SHA=$(sha256sum "$TMP/winehq.key" | cut -d' ' -f1)
  if [ "$KEY_SHA" != "$WINEHQ_KEY_SHA256" ]; then
    command -v gpg >/dev/null || stop 4 "WineHQ's key file changed (sha256 $KEY_SHA) and gpg isn't installed to check it. Nothing was installed."
    grep -q "^fpr:::::::::$WINEHQ_KEY_FPR:" <<< "$(gpg --show-keys --with-colons "$TMP/winehq.key" 2>/dev/null || true)" \
      || stop 4 "The downloaded WineHQ key is not WineHQ's key ($WINEHQ_KEY_FPR). Nothing was installed."
  fi
  say "  WineHQ key checked."
fi
if [ "$NEED_SRC" -eq 1 ]; then
  cat > "$TMP/winehq-$CODENAME.sources" <<EOF
Types: deb
URIs: https://dl.winehq.org/wine-builds/ubuntu
Suites: $CODENAME
Components: main
Architectures: amd64 i386
Signed-By: $WINEHQ_KEYRING
EOF
fi
for c in "${PLAN2[@]}"; do run_sudo "$c"; done

[ -x "$WINE" ] || stop 5 "Wine is not at $WINE after the install."
WINE_GOT=$("$WINE" --version 2>/dev/null || true)
[ "$WINE_GOT" = "wine-$WINE_BASE_VER (Staging)" ] || stop 5 "Expected wine-$WINE_BASE_VER (Staging), found '$WINE_GOT'."
say "  OK: $WINE_GOT"

# ---------- step 3: OpenGirl's own Wine folder ----------
say ""
say "== Wine folder $PFX"
export WINEPREFIX="$PFX" WINEARCH=win64 WINEDEBUG=-all WINEDLLOVERRIDES="$WINE_OVR"
mkdir -p "$DLDIR"
if [ -f "$PFX/system.reg" ]; then
  say "  Already there."
else
  timeout 600 "$WINE" wineboot -u || say "  (wineboot exit $?)"
  timeout 120 "$WINESERVER" -w || true
  [ -f "$PFX/system.reg" ] || stop 5 "Wine could not set up $PFX."
  say "  Created."
fi

# ---------- step 4: OpenGirl Setup (check + download + run) ----------
say ""
say "== OpenGirl Setup"
resolve_release

APPDIR=$(find_appdir || true)
if [ -n "$APPDIR" ] && [ -f "$MARKER" ] && [ "$(cat "$MARKER")" = "$REL_VER $REL_SHA" ]; then
  say "  $REL_VER is already installed."
else
  if viewer_running; then
    stop 1 "OpenGirl is running. Quit it (press Esc three times), then run this again. Nothing was installed."
  fi
  if [ -n "$APPDIR" ]; then
    say "  Installed now: $(cut -d' ' -f1 "$MARKER" 2>/dev/null || echo unknown version). $REL_VER goes over it; your settings and logins stay."
  fi
  SETUP_EXE="$DLDIR/$(basename "$REL_URL")"
  if [ -f "$SETUP_EXE" ] && [ "$(sha256sum "$SETUP_EXE" | cut -d' ' -f1)" = "$REL_SHA" ]; then
    say "  Already downloaded: $SETUP_EXE"
  else
    say "  Downloading $REL_URL ..."
    curl -fsSL --retry 3 -o "$SETUP_EXE.part" "$REL_URL" \
      || { rm -f -- "$SETUP_EXE.part"; stop 4 "The download of $REL_URL failed. Check your internet connection and try again. Nothing was installed."; }
    GOT_SHA=$(sha256sum "$SETUP_EXE.part" | cut -d' ' -f1)
    if [ "$GOT_SHA" != "$REL_SHA" ]; then
      rm -f -- "$SETUP_EXE.part"
      stop 4 "The downloaded Setup's SHA-256 ($GOT_SHA) is not the published one ($REL_SHA). It was deleted; nothing was installed."
    fi
    mv -f -- "$SETUP_EXE.part" "$SETUP_EXE"
    say "  Downloaded and SHA-256 checked: $SETUP_EXE"
  fi

  SETUP_LOG="$LOGDIR/install-$REL_VER.log"
  SETUP_LOG_WIN="Z:${SETUP_LOG//\//\\}"
  say "  Running Setup silently (this takes a minute)..."
  RC=0
  timeout 900 "$WINE" "$SETUP_EXE" /VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- \
    '/MERGETASKS=!desktopicon' "/LOG=$SETUP_LOG_WIN" || RC=$?
  timeout 120 "$WINESERVER" -w || true
  APPDIR=$(find_appdir || true)
  if [ "$RC" -ne 0 ] || [ -z "$APPDIR" ]; then
    if [ -f "$SETUP_LOG" ]; then tail -n 15 "$SETUP_LOG"; fi
    stop 5 "OpenGirl Setup failed (exit $RC). Its log: $SETUP_LOG"
  fi
  printf '%s %s\n' "$REL_VER" "$REL_SHA" > "$MARKER"
  say "  Installed to $APPDIR"
  # Older Setups in downloads/ are not needed any more; this one stays for a repair run.
  find "$DLDIR" -maxdepth 1 -type f -name "${SETUP_NAME_PREFIX}*.exe" ! -name "$(basename "$SETUP_EXE")" -delete
fi

# ---------- step 5: launcher + menu entry ----------
say ""
say "== Launcher"
APPDIR_REL="${APPDIR#"$PFX"/drive_c/}"
APPDIR_WIN="C:\\${APPDIR_REL//\//\\}"
cat > "$RUNNER.tmp" <<EOF
#!/usr/bin/env bash
# Starts OpenGirl under Wine the way START HERE.cmd does on Windows (same settings, same logs\\ folder).
# Written by opengirl_linux_setup.sh ($REL_VER); run that again to update OpenGirl.
export WINEPREFIX=$(printf '%q' "$PFX")
export WINEDLLOVERRIDES='$WINE_OVR'
export WINEDEBUG="\${WINEDEBUG:-fixme-all}"
cd $(printf '%q' "$APPDIR") || exit 1
mkdir -p logs
# A hang dump, if one is ever written, goes to logs\\ as well. (Each setting is given under the old name too.)
export OPENGIRL_HANGWD_DIR=$(printf '%q' "$APPDIR_WIN\\logs")
export BABYGIRL_HANGWD_DIR="\$OPENGIRL_HANGWD_DIR"
# Ctrl+Shift+O (a developer dump) is switched off: in a busy region it can freeze OpenGirl for over a minute.
export OPENGIRL_ORACLE_CHORD=0
export BABYGIRL_ORACLE_CHORD=0
# The per-frame occlusion check line is for test runs only. A value you set yourself is kept (the new name wins).
if [ -z "\${OPENGIRL_HIZNP:-}" ] && [ -n "\${BABYGIRL_HIZNP:-}" ]; then OPENGIRL_HIZNP=\$BABYGIRL_HIZNP; fi
export OPENGIRL_HIZNP="\${OPENGIRL_HIZNP:-0}"
export BABYGIRL_HIZNP="\$OPENGIRL_HIZNP"
# At most 6 worker threads, and never more than this PC has.
N=\$(nproc 2>/dev/null || echo 1)
if [ "\$N" -gt 6 ]; then N=6; fi
if [ "\$N" -lt 1 ]; then N=1; fi
export GHCRTS="-N\$N -qn\$N"
LOG="logs/opengirl_\$(date +%Y%m%d_%H%M%S).log"
# Keep the 10 newest logs (this run's included); logs from before the rename count and age out too.
find logs -maxdepth 1 -type f \\( -name 'opengirl_*.log' -o -name 'babygirl_*.log' \\) -printf '%T@ %p\\n' |
  sort -rn | tail -n +10 | cut -d' ' -f2- | while IFS= read -r f; do rm -f -- "\$f"; done
echo "OpenGirl is starting. The first start can take a minute. To quit OpenGirl, press Esc three times."
echo "Log: \$PWD/\$LOG"
$(printf '%q' "$WINE") ./opengirl.exe "\$@" > "\$LOG" 2>&1
RC=\$?
echo "[START HERE] opengirl.exe exited with code \$RC" >> "\$LOG"
if [ "\$RC" -ne 0 ]; then
  MSG="OpenGirl closed with an error (code \$RC)."
  if [ "\$RC" -eq 222 ]; then MSG="\$MSG Your graphics driver stopped responding."; fi
  MSG="\$MSG Please send this log to support@opengirlviewer.com or the OpenGirl Official Discord: \$PWD/\$LOG"
  echo "\$MSG" >&2
  if command -v notify-send >/dev/null; then notify-send "OpenGirl" "\$MSG" || true; fi
fi
exit "\$RC"
EOF
chmod 755 "$RUNNER.tmp"
mv -f -- "$RUNNER.tmp" "$RUNNER"
mkdir -p "$APPS_DIR"
cat > "$DESKTOP_FILE.tmp" <<EOF
[Desktop Entry]
Type=Application
Name=OpenGirl
Comment=OpenGirl viewer (Windows build, runs under Wine)
Exec="$RUNNER"
Path=$APPDIR
Icon=applications-games
Terminal=false
Categories=Game;Network;
StartupWMClass=opengirl.exe
EOF
mv -f -- "$DESKTOP_FILE.tmp" "$DESKTOP_FILE"
# The start script and menu entry from before the rename start an exe that Setup has now removed.
if [ -f "$OLD_DESKTOP_FILE" ] && grep -qF "$OLD_RUNNER" "$OLD_DESKTOP_FILE"; then
  rm -f -- "$OLD_DESKTOP_FILE"; say "  Removed the old menu entry $OLD_DESKTOP_FILE"
fi
if [ -f "$OLD_RUNNER" ]; then rm -f -- "$OLD_RUNNER"; say "  Removed the old start script $OLD_RUNNER"; fi
if command -v update-desktop-database >/dev/null; then
  update-desktop-database "$APPS_DIR" >/dev/null 2>&1 || true
fi
say "  Menu entry: $DESKTOP_FILE"
say "  Start script: $RUNNER"
say "  logs: $APPDIR/logs (can grow to several GB; delete freely)"
say "  Setup logs: $LOGDIR"

say ""
say "DONE: OpenGirl $REL_VER is installed. Start it from your menu (OpenGirl), or run: $RUNNER"
if [ -n "$WANT_VER" ]; then say "(You asked for $REL_VER. To move to the current release, run this again without --version.)"; fi
say "To update OpenGirl later, run this script again."
say "Uninstall (one line; also deletes OpenGirl's settings, logins and cache):"
say "  rm -rf $(printf '%q' "$OG_HOME") $(printf '%q' "$DESKTOP_FILE") && sudo apt-mark unhold ${WINE_PKGS[*]}"
say "  (Wine itself stays installed. To remove it too: sudo apt remove ${WINE_PKGS[*]})"
exit 0
