#!/usr/bin/env bash
# aseprite-compiler: automated build pipeline for Aseprite.
# Run next to a checkout of github.com/aseprite/aseprite, or let it clone one.
set -uo pipefail

# Paths, overridable via env vars.
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="${ASEPRITE_REPO_DIR:-}"
DEPS_DIR="${ASEPRITE_COMPILER_DEPS_DIR:-$SELF_DIR/deps}"
BUILD_ROOT="${ASEPRITE_COMPILER_BUILD_DIR:-$SELF_DIR/build}"
LOG_DIR="${ASEPRITE_COMPILER_LOG_DIR:-$SELF_DIR/logs}"
STATE_DIR="$DEPS_DIR/.state"

# ── Defaults (overridable via flags, see --help) ─────────────────────
BUILD_TYPE=RelWithDebInfo
BUILD_NAME=release
JOBS=""
DO_CLEAN=0
DO_RECONFIGURE=0
DO_RUN=0
SKIP_SYSTEM_DEPS=0
FORCE_SYSTEM_DEPS=0
HEALTH_ONLY=0
DRY_RUN=0
SKIA_DIR_OVERRIDE="${SKIA_DIR:-}"
CLONE_URL="${ASEPRITE_REPO_URL:-https://github.com/aseprite/aseprite.git}"
AUTO_CLONE=0
NO_CLONE=0
KEEP_REPO=0
DELETE_REPO=0
CLONED_THIS_RUN=0
AUTO_PULL=0
NO_PULL=0
BIN_INSTALL_DIR="${ASEPRITE_INSTALL_BIN_DIR:-$HOME/.local/bin}"
DATA_INSTALL_DIR="${ASEPRITE_INSTALL_DATA_DIR:-$HOME/.local/share/aseprite}"
INSTALL_BIN=0
NO_INSTALL_BIN=0
DESKTOP_ENTRY=0
NO_DESKTOP_ENTRY=0
INSTALLED_BIN_PATH=""

# ── Colors (gated on TTY) ─────────────────────────────────────────────
if [[ -t 1 ]]; then
  R=$'\033[0;31m'  G=$'\033[0;32m'  Y=$'\033[1;33m'
  B=$'\033[0;34m'  C=$'\033[0;36m'  M=$'\033[0;35m'
  BOLD=$'\033[1m'  DIM=$'\033[2m'   NC=$'\033[0m'
else
  R='' G='' Y='' B='' C='' M='' BOLD='' DIM='' NC=''
fi

die()  { echo -e "${R}✗  $*${NC}" >&2; exit 1; }
ok()   { echo -e "${G}✓${NC}  $*"; }
warn() { echo -e "${Y}⚠${NC}  $*"; }
info() { echo -e "${B}·${NC}  $*"; }
step() { echo -e "\n${BOLD}${M}== $* ==${NC}"; }

ask_yn() {
  # ask_yn "question" [Y|N default] -> 0 = yes, 1 = no. Empty input (incl. no TTY) uses the default.
  local question="$1" default="${2:-N}" suffix="[y/N]" reply
  [[ "$default" == "Y" ]] && suffix="[Y/n]"
  read -r -p "$(echo -e "  ${Y}${question}${NC} ${suffix} ")" reply
  reply="${reply:-$default}"
  [[ "$reply" =~ ^[yY] ]]
}

must_confirm() {
  # must_confirm "message" -> 0 only if the user types the literal word "yes"
  local reply
  read -r -p "$(echo -e "  ${R}${1:-Type 'yes' to confirm}:${NC} ")" reply
  [[ "$reply" == "yes" ]]
}

trap 'ec=$?; if [[ $ec -ne 0 && $HEALTH_ONLY -eq 0 ]]; then echo -e "\n${R}✗  Failed (exit $ec). Full log: ${LOG_FILE:-none}${NC}" >&2; fi' EXIT

# ── Usage ──────────────────────────────────────────────────────────────
usage() {
  cat <<EOF
${BOLD}aseprite-compiler${NC}: automated Aseprite build

Usage: $(basename "$0") [options]

  --repo <path>       Path to the Aseprite checkout (default: auto-detect
                       a sibling "aseprite" directory next to this tool)
  --repo-url <url>    Git URL to clone if the repo is missing
                       (default: https://github.com/aseprite/aseprite.git)
  --auto-clone        Clone the missing repo without asking
  --no-clone          Never offer to clone; fail if the repo is missing
  --auto-pull         Pull an outdated repo without asking
  --no-pull           Never check or pull for repo updates
  --debug             Build a Debug binary instead of RelWithDebInfo
  --jobs <N>          Parallel build jobs (default: all CPU cores)
  --skia-dir <path>   Use an existing Skia build instead of downloading one
  --clean             Remove the build directory first (asks to confirm)
  --reconfigure       Force cmake to re-run even if already configured
  --run               Launch Aseprite after a successful build
  --bin-dir <path>    Where the "aseprite" symlink goes (default: ~/.local/bin)
  --install-bin       Install without asking
  --no-install-bin    Don't offer to install
  --desktop-entry     Add the app menu entry without asking
  --no-desktop-entry  Don't offer to add an app menu entry
  --keep-repo         Don't offer to delete the repo after a successful build
  --delete-repo       Delete the repo after a successful build without asking
  --skip-system-deps  Don't check/install OS packages
  --force-system-deps Re-run the OS package install even if already done
  --dry-run           Print what would happen, change nothing
  --health            Report dependency/build status and exit
  -h, --help          Show this help

Default answers: clone a missing repo (Y), pull an outdated repo (Y), install
or update the binary (Y), add a desktop entry if none exists (Y), delete the
source checkout afterward (N). Each has a flag pair above to skip its prompt
and force the answer instead.

Env overrides: ASEPRITE_REPO_DIR, ASEPRITE_REPO_URL, ASEPRITE_COMPILER_DEPS_DIR,
               ASEPRITE_COMPILER_BUILD_DIR, ASEPRITE_COMPILER_LOG_DIR, SKIA_DIR,
               ASEPRITE_INSTALL_BIN_DIR, ASEPRITE_INSTALL_DATA_DIR
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo) REPO_DIR="$2"; shift 2 ;;
    --repo-url) CLONE_URL="$2"; shift 2 ;;
    --auto-clone) AUTO_CLONE=1; shift ;;
    --no-clone) NO_CLONE=1; shift ;;
    --auto-pull) AUTO_PULL=1; shift ;;
    --no-pull) NO_PULL=1; shift ;;
    --debug) BUILD_TYPE=Debug; BUILD_NAME=debug; shift ;;
    --jobs) JOBS="$2"; shift 2 ;;
    --skia-dir) SKIA_DIR_OVERRIDE="$2"; shift 2 ;;
    --clean) DO_CLEAN=1; shift ;;
    --reconfigure) DO_RECONFIGURE=1; shift ;;
    --run) DO_RUN=1; shift ;;
    --bin-dir) BIN_INSTALL_DIR="$2"; shift 2 ;;
    --install-bin) INSTALL_BIN=1; shift ;;
    --no-install-bin) NO_INSTALL_BIN=1; shift ;;
    --desktop-entry) DESKTOP_ENTRY=1; shift ;;
    --no-desktop-entry) NO_DESKTOP_ENTRY=1; shift ;;
    --keep-repo) KEEP_REPO=1; shift ;;
    --delete-repo) DELETE_REPO=1; shift ;;
    --skip-system-deps) SKIP_SYSTEM_DEPS=1; shift ;;
    --force-system-deps) FORCE_SYSTEM_DEPS=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    --health) HEALTH_ONLY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "Unknown option: $1 (see --help)" ;;
  esac
done

[[ $AUTO_CLONE -eq 1 && $NO_CLONE -eq 1 ]] && die "--auto-clone and --no-clone are mutually exclusive."
[[ $KEEP_REPO -eq 1 && $DELETE_REPO -eq 1 ]] && die "--keep-repo and --delete-repo are mutually exclusive."
[[ $INSTALL_BIN -eq 1 && $NO_INSTALL_BIN -eq 1 ]] && die "--install-bin and --no-install-bin are mutually exclusive."
[[ $DESKTOP_ENTRY -eq 1 && $NO_DESKTOP_ENTRY -eq 1 ]] && die "--desktop-entry and --no-desktop-entry are mutually exclusive."
[[ $AUTO_PULL -eq 1 && $NO_PULL -eq 1 ]] && die "--auto-pull and --no-pull are mutually exclusive."

mkdir -p "$DEPS_DIR" "$BUILD_ROOT" "$LOG_DIR" "$STATE_DIR"
LOG_FILE="$LOG_DIR/build-$(date +%Y%m%d-%H%M%S).log"

# Mirror everything to the log file too, from here on.
if [[ $HEALTH_ONLY -eq 0 ]]; then
  exec > >(tee -a "$LOG_FILE") 2>&1
fi

run() {
  # run <description> -- <command...>: logs, respects --dry-run
  local desc="$1"; shift
  [[ "$1" == "--" ]] && shift
  info "$desc"
  if [[ $DRY_RUN -eq 1 ]]; then
    echo -e "  ${DIM}\$ $*${NC}"
    return 0
  fi
  "$@"
}

retry() {
  # retry <tries> <delay-seconds> -- <command...>
  local tries="$1" delay="$2"; shift 2
  [[ "$1" == "--" ]] && shift
  local n=1
  until "$@"; do
    if [[ $n -ge $tries ]]; then
      return 1
    fi
    warn "Attempt $n/$tries failed, retrying in ${delay}s..."
    sleep "$delay"
    n=$((n + 1))
    delay=$((delay * 2))
  done
  return 0
}

# ── 1. Locate the Aseprite repo ───────────────────────────────────────
is_aseprite_repo() {
  [[ -f "$1/EULA.txt" && -f "$1/.gitmodules" && -f "$1/CMakeLists.txt" ]] || return 1
  grep -q 'project(aseprite' "$1/CMakeLists.txt" 2>/dev/null
}

clone_repo_into() {
  local dest="$1"

  if [[ $DRY_RUN -eq 1 ]]; then
    info "Would run: git clone --recursive $CLONE_URL \"$dest\""
    return 0
  fi

  attempt_clone() {
    [[ -e "$dest" ]] && rm -rf "$dest"
    git clone --recursive "$CLONE_URL" "$dest"
  }

  info "Cloning $CLONE_URL into $dest"
  retry 3 5 -- attempt_clone
}

# Offers to clone into $1. On yes (or --auto-clone), clones and sets REPO_DIR.
# Returns 1 (without dying) if the user declines, so the caller can decide what's next.
offer_clone() {
  local dest="$1"

  if [[ $DRY_RUN -eq 1 ]]; then
    info "Would ask to clone $CLONE_URL into $dest (dry run, not prompting)"
    return 1
  fi

  if [[ $NO_CLONE -eq 1 ]]; then
    return 1
  fi

  if [[ $AUTO_CLONE -eq 0 ]]; then
    ask_yn "No Aseprite checkout found. Clone $CLONE_URL into $dest?" Y || return 1
  fi

  clone_repo_into "$dest" || die "Failed to clone $CLONE_URL after 3 attempts."

  is_aseprite_repo "$dest" || die "Cloned $CLONE_URL into $dest but it doesn't look like the Aseprite repo."
  REPO_DIR="$dest"
  CLONED_THIS_RUN=1
  ok "Cloned to $REPO_DIR"
  return 0
}

locate_repo() {
  step "Locating Aseprite checkout"
  if [[ -n "$REPO_DIR" ]]; then
    local requested="$REPO_DIR"
    local resolved; resolved="$(cd "$requested" 2>/dev/null && pwd || true)"

    if [[ -n "$resolved" ]]; then
      is_aseprite_repo "$resolved" || \
        die "--repo was given but '$resolved' doesn't look like an Aseprite checkout (missing EULA.txt/.gitmodules/CMakeLists.txt)"
      REPO_DIR="$resolved"
      ok "Using repo at $REPO_DIR (explicit --repo)"
      return
    fi

    # Path doesn't exist yet, offer to clone straight into it.
    offer_clone "$requested" && return
    die "--repo '$requested' doesn't exist.\nClone it first: git clone --recursive $CLONE_URL \"$requested\"\nOr re-run with --auto-clone."
  fi

  local parent default_dir scan matches=()
  parent="$(dirname "$SELF_DIR")"
  default_dir="$parent/aseprite"

  if [[ -d "$default_dir" ]] && is_aseprite_repo "$default_dir"; then
    REPO_DIR="$default_dir"
    ok "Found sibling repo at $REPO_DIR"
    return
  fi

  # Fall back to scanning all sibling directories.
  for scan in "$parent"/*/; do
    scan="${scan%/}"
    [[ "$scan" == "$SELF_DIR" ]] && continue
    is_aseprite_repo "$scan" && matches+=("$scan")
  done

  if [[ ${#matches[@]} -eq 1 ]]; then
    REPO_DIR="${matches[0]}"
    ok "Found sibling repo at $REPO_DIR"
    return
  elif [[ ${#matches[@]} -gt 1 ]]; then
    die "Multiple Aseprite checkouts found next to $SELF_DIR: ${matches[*]}\nPick one with --repo <path>."
  fi

  # Nothing found anywhere: offer to clone the default sibling location,
  # unless something already occupies it (don't clobber unrelated content).
  if [[ -e "$default_dir" ]]; then
    die "No Aseprite checkout found next to $SELF_DIR, and '$default_dir' already exists but isn't one.\nPoint at an existing checkout with --repo <path>, or move '$default_dir' aside."
  fi

  offer_clone "$default_dir" && return
  die "No Aseprite checkout found next to $SELF_DIR.\nClone it first: git clone --recursive $CLONE_URL \"$default_dir\"\nOr point at an existing one with --repo <path>, or re-run with --auto-clone."
}

ensure_repo_up_to_date() {
  if [[ $CLONED_THIS_RUN -eq 1 || $NO_PULL -eq 1 || $DRY_RUN -eq 1 ]]; then
    return
  fi

  step "Checking repo is up to date"

  local branch
  branch="$(git -C "$REPO_DIR" symbolic-ref --short -q HEAD)" || { info "Detached HEAD, skipping update check"; return; }

  local upstream
  upstream="$(git -C "$REPO_DIR" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null)" || { info "No upstream tracking branch for '$branch', skipping update check"; return; }

  if ! retry 3 5 -- git -C "$REPO_DIR" fetch --quiet; then
    warn "Could not fetch from remote, skipping update check"
    return
  fi

  local local_rev remote_rev base_rev
  local_rev="$(git -C "$REPO_DIR" rev-parse HEAD)"
  remote_rev="$(git -C "$REPO_DIR" rev-parse "$upstream")"
  if [[ "$local_rev" == "$remote_rev" ]]; then
    ok "Repo is up to date"
    return
  fi

  base_rev="$(git -C "$REPO_DIR" merge-base HEAD "$upstream")"
  if [[ "$base_rev" != "$local_rev" ]]; then
    warn "Local branch '$branch' has diverged from '$upstream', not pulling automatically"
    return
  fi

  if git -C "$REPO_DIR" status --porcelain | grep -q .; then
    warn "Repo is behind '$upstream' but has uncommitted changes, not pulling automatically"
    return
  fi

  if [[ $AUTO_PULL -eq 0 ]]; then
    ask_yn "Repo is behind $upstream. Pull latest changes?" Y || { info "Not pulling"; return; }
  fi

  if ! retry 3 5 -- git -C "$REPO_DIR" merge --ff-only "$upstream"; then
    die "Failed to fast-forward to $upstream."
  fi
  ok "Updated to $(git -C "$REPO_DIR" rev-parse --short HEAD)"
}

# ── 2. Platform detection ─────────────────────────────────────────────
OS_NAME=""; CPU=""; PKG_MANAGER=""

detect_platform() {
  step "Detecting platform"
  case "$(uname -s)" in
    Linux) OS_NAME=linux ;;
    Darwin) OS_NAME=macos ;;
    *) die "Unsupported OS: $(uname -s). This script covers Linux and macOS; on Windows use the repo's build.cmd/build.ps1." ;;
  esac

  case "$(uname -m)" in
    x86_64|amd64) CPU=x64 ;;
    arm64|aarch64) CPU=arm64 ;;
    *) die "Unsupported CPU architecture: $(uname -m)" ;;
  esac

  if [[ "$OS_NAME" == linux ]]; then
    if command -v apt-get &>/dev/null; then PKG_MANAGER=apt
    elif command -v dnf &>/dev/null; then PKG_MANAGER=dnf
    elif command -v pacman &>/dev/null; then PKG_MANAGER=pacman
    elif command -v zypper &>/dev/null; then PKG_MANAGER=zypper
    else warn "No known package manager found (apt/dnf/pacman/zypper). Skipping automatic dependency installation."
    fi
  else
    command -v brew &>/dev/null && PKG_MANAGER=brew
  fi

  ok "OS=$OS_NAME CPU=$CPU PkgManager=${PKG_MANAGER:-none}"
}

# ── 3. System dependencies ────────────────────────────────────────────
REQUIRED_CMDS=(git cmake ninja curl unzip)

missing_cmds() {
  local missing=()
  for c in "${REQUIRED_CMDS[@]}"; do
    command -v "$c" &>/dev/null || missing+=("$c")
  done
  # Need at least one C++ compiler.
  if ! command -v clang++ &>/dev/null && ! command -v g++ &>/dev/null; then
    missing+=("c++-compiler")
  fi
  [[ ${#missing[@]} -gt 0 ]] && printf '%s\n' "${missing[@]}"
  return 0
}

install_system_deps() {
  step "Checking system dependencies"

  if [[ $SKIP_SYSTEM_DEPS -eq 1 ]]; then
    warn "Skipping system dependency check (--skip-system-deps)"
    return
  fi

  local sentinel="$STATE_DIR/system-deps-$PKG_MANAGER.done"
  local missing; mapfile -t missing < <(missing_cmds)

  if [[ -f "$sentinel" && $FORCE_SYSTEM_DEPS -eq 0 && ${#missing[@]} -eq 0 ]]; then
    ok "System dependencies already satisfied (cached)"
    return
  fi

  if [[ -z "$PKG_MANAGER" ]]; then
    if [[ ${#missing[@]} -gt 0 ]]; then
      die "Missing tools (${missing[*]}) and no supported package manager was found. Install them manually and re-run."
    fi
    ok "Required commands present; no package manager to manage dev libraries, assuming they're installed."
    return
  fi

  local pkgs=()
  case "$PKG_MANAGER" in
    apt)
      pkgs=(g++ clang cmake ninja-build unzip curl git pkg-config
            libx11-dev libxcursor-dev libxi-dev libxrandr-dev
            libgl1-mesa-dev libfontconfig1-dev)
      ;;
    dnf)
      pkgs=(gcc-c++ clang cmake ninja-build unzip curl git pkgconf-pkg-config
            libX11-devel libXcursor-devel libXi-devel libXrandr-devel
            mesa-libGL-devel fontconfig-devel)
      ;;
    pacman)
      pkgs=(gcc clang cmake ninja unzip curl git pkgconf
            libx11 libxcursor libxi libxrandr mesa fontconfig libwebp)
      ;;
    zypper)
      pkgs=(gcc-c++ clang cmake ninja unzip curl git pkg-config
            libX11-devel libXcursor-devel libXi-devel libXrandr-devel
            Mesa-libGL-devel fontconfig-devel)
      ;;
    brew)
      if ! xcode-select -p &>/dev/null; then
        warn "Xcode Command Line Tools aren't installed."
        if [[ $DRY_RUN -eq 0 ]]; then
          xcode-select --install || true
        fi
        die "Finish the Xcode Command Line Tools install (a GUI prompt should have appeared), then re-run this script."
      fi
      pkgs=(cmake ninja curl)
      ;;
  esac

  info "Installing: ${pkgs[*]}"
  local install_cmd=()
  case "$PKG_MANAGER" in
    apt)    install_cmd=(sudo apt-get install -y "${pkgs[@]}") ;;
    dnf)    install_cmd=(sudo dnf install -y "${pkgs[@]}") ;;
    pacman) install_cmd=(sudo pacman -S --needed --noconfirm "${pkgs[@]}") ;;
    zypper) install_cmd=(sudo zypper install -y "${pkgs[@]}") ;;
    brew)   install_cmd=(brew install "${pkgs[@]}") ;;
  esac

  if [[ $DRY_RUN -eq 1 ]]; then
    echo -e "  ${DIM}\$ ${install_cmd[*]}${NC}"
  else
    if [[ "$PKG_MANAGER" == apt ]]; then
      sudo apt-get update -y || warn "apt-get update failed, continuing with install anyway"
    fi
    if ! "${install_cmd[@]}"; then
      die "System package install failed. Re-run manually:\n  ${install_cmd[*]}"
    fi
    touch "$sentinel"
  fi

  mapfile -t missing < <(missing_cmds)
  if [[ ${#missing[@]} -gt 0 && $DRY_RUN -eq 0 ]]; then
    die "Still missing after install: ${missing[*]}. Install these manually and re-run."
  fi
  ok "System dependencies satisfied"
}

# ── 4. Git submodules ──────────────────────────────────────────────────
ensure_submodules() {
  step "Checking git submodules"

  # "status" prefixes: '-' not initialized, '+' checked out at the wrong
  # commit (e.g. after a superproject pull bumped a submodule pointer).
  # A plain presence check would miss both after ensure_repo_up_to_date
  # fast-forwards the repo, so this checks the actual pinned commit.
  local need_update=0
  if git -C "$REPO_DIR" submodule status --recursive 2>/dev/null | grep -qE '^[-+]'; then
    need_update=1
  fi

  if [[ $need_update -eq 0 && -f "$REPO_DIR/laf/misc/skia-tag.txt" ]]; then
    ok "Submodules already checked out"
    return
  fi

  if [[ $DRY_RUN -eq 1 ]]; then
    info "Would run: git submodule update --init --recursive"
    return
  fi

  info "Fetching submodules (git submodule update --init --recursive)"
  if ! retry 3 5 -- git -C "$REPO_DIR" submodule update --init --recursive; then
    die "Failed to fetch git submodules after 3 attempts. Check your network connection and re-run."
  fi
  ok "Submodules ready"
}

# ── 5. Skia ────────────────────────────────────────────────────────────
SKIA_DIR=""; SKIA_LIBRARY_DIR=""

resolve_skia() {
  step "Resolving Skia dependency"

  if [[ -n "$SKIA_DIR_OVERRIDE" ]]; then
    SKIA_DIR="$SKIA_DIR_OVERRIDE"
    SKIA_LIBRARY_DIR="$SKIA_DIR/out/Release-$CPU"
    [[ -d "$SKIA_LIBRARY_DIR" ]] || die "--skia-dir/\$SKIA_DIR was given but $SKIA_LIBRARY_DIR doesn't exist."
    ok "Using explicit Skia at $SKIA_DIR"
    return
  fi

  local tag_file="$REPO_DIR/laf/misc/skia-tag.txt"
  if [[ ! -f "$tag_file" ]]; then
    if [[ $DRY_RUN -eq 1 ]]; then
      info "Skia tag file not present yet (submodules not fetched). Skipping in dry run"
      return
    fi
    die "laf/misc/skia-tag.txt not found. Submodules didn't check out correctly."
  fi
  local skia_tag; skia_tag="$(cat "$tag_file")"
  local dir_name="skia-$(cut -d- -f1 <<<"$skia_tag")"

  SKIA_DIR="$DEPS_DIR/$dir_name"
  SKIA_LIBRARY_DIR="$SKIA_DIR/out/Release-$CPU"
  mkdir -p "$SKIA_DIR"

  if [[ -d "$SKIA_LIBRARY_DIR" && -n "$(ls -A "$SKIA_LIBRARY_DIR" 2>/dev/null)" ]]; then
    ok "Skia already present at $SKIA_LIBRARY_DIR"
    return
  fi

  info "Skia not found locally, downloading prebuilt package for tag $skia_tag"
  if [[ $DRY_RUN -eq 1 ]]; then
    info "Would download via laf/misc/skia-url.sh Release into $SKIA_DIR"
    return
  fi

  local skia_url; skia_url="$(bash "$REPO_DIR/laf/misc/skia-url.sh" Release)"
  [[ -n "$skia_url" ]] || die "Could not determine Skia download URL (laf/misc/skia-url.sh returned nothing)."
  local skia_file="$SKIA_DIR/$(basename "$skia_url")"

  download_and_extract_skia() {
    if [[ ! -f "$skia_file" ]]; then
      info "Downloading $skia_url"
      curl --ssl-revoke-best-effort -L --fail -o "$skia_file.part" "$skia_url" || return 1
      mv "$skia_file.part" "$skia_file"
    fi
    if ! unzip -tq "$skia_file" &>/dev/null; then
      warn "Downloaded Skia archive is corrupt, removing and retrying"
      rm -f "$skia_file"
      return 1
    fi
    unzip -n -q -d "$SKIA_DIR" "$skia_file"
  }

  if ! retry 3 10 -- download_and_extract_skia; then
    die "Failed to download/extract Skia after 3 attempts. Check your network connection, or point at a manually built copy with --skia-dir."
  fi

  [[ -d "$SKIA_LIBRARY_DIR" ]] || die "Skia archive extracted but $SKIA_LIBRARY_DIR still doesn't exist. Unexpected archive layout."
  ok "Skia ready at $SKIA_LIBRARY_DIR"
}

# ── 6. Configure ───────────────────────────────────────────────────────
BUILD_DIR=""

configure_build() {
  step "Configuring build ($BUILD_TYPE)"
  BUILD_DIR="$BUILD_ROOT/$BUILD_NAME"

  if [[ $DO_CLEAN -eq 1 && -d "$BUILD_DIR" ]]; then
    read -r -p "$(echo -e "  ${Y}Delete $BUILD_DIR and start fresh? [y/N]${NC} ")" reply
    if [[ "$reply" =~ ^[yY] ]]; then
      [[ $DRY_RUN -eq 1 ]] && info "Would remove $BUILD_DIR" || rm -rf "$BUILD_DIR"
      ok "Removed $BUILD_DIR"
    else
      warn "Skipping clean"
    fi
  fi

  mkdir -p "$BUILD_DIR"

  if [[ -f "$BUILD_DIR/CMakeCache.txt" && $DO_RECONFIGURE -eq 0 ]]; then
    ok "Already configured at $BUILD_DIR (use --reconfigure to force)"
    return
  fi

  local extra_flags=()
  if [[ "$OS_NAME" == macos ]]; then
    extra_flags+=(-DCMAKE_OSX_DEPLOYMENT_TARGET=11.0)
  fi

  if [[ $DRY_RUN -eq 1 ]]; then
    info "Would run: cmake -B $BUILD_DIR -S $REPO_DIR -G Ninja -DCMAKE_BUILD_TYPE=$BUILD_TYPE -DLAF_BACKEND=skia -DSKIA_DIR=$SKIA_DIR -DSKIA_LIBRARY_DIR=$SKIA_LIBRARY_DIR ${extra_flags[*]}"
    return
  fi

  info "Running cmake"
  if ! cmake -B "$BUILD_DIR" -S "$REPO_DIR" -G Ninja \
       -DCMAKE_BUILD_TYPE="$BUILD_TYPE" \
       -DLAF_BACKEND=skia \
       -DSKIA_DIR="$SKIA_DIR" \
       -DSKIA_LIBRARY_DIR="$SKIA_LIBRARY_DIR" \
       "${extra_flags[@]}"; then
    die "cmake configuration failed. See $LOG_FILE for details."
  fi
  ok "Configured at $BUILD_DIR"
}

# ── 7. Build ───────────────────────────────────────────────────────────
diagnose_build_failure() {
  local log="$1"
  if grep -qE "fatal error: .*\.h: No such file or directory" "$log"; then
    warn "Looks like a missing development header. Try: --force-system-deps"
  fi
  if grep -qi "No space left on device" "$log"; then
    warn "Build ran out of disk space."
  fi
  if grep -qiE "internal compiler error|Killed" "$log"; then
    warn "Compiler crashed or was OOM-killed, likely too many parallel jobs for available RAM. Retrying with fewer jobs..."
    return 0
  fi
  return 1
}

run_build() {
  step "Building Aseprite ($BUILD_TYPE)"
  local jobs="${JOBS:-$( (command -v nproc &>/dev/null && nproc) || sysctl -n hw.ncpu 2>/dev/null || echo 4)}"

  if [[ $DRY_RUN -eq 1 ]]; then
    info "Would run: cmake --build $BUILD_DIR --target aseprite --parallel $jobs"
    return
  fi

  info "Using $jobs parallel jobs"
  if cmake --build "$BUILD_DIR" --target aseprite --parallel "$jobs"; then
    ok "Build succeeded"
    return
  fi

  warn "Build failed, inspecting log for known issues"
  if diagnose_build_failure "$LOG_FILE" && [[ "$jobs" != "1" ]]; then
    info "Retrying single-threaded for a clearer error"
    if cmake --build "$BUILD_DIR" --target aseprite --parallel 1; then
      ok "Build succeeded on retry"
      return
    fi
  fi

  die "Build failed. Full log: $LOG_FILE"
}

# ── 8. Optional post-build install ─────────────────────────────────────
# Copies src/ into dst/, removing anything in dst/ that no longer exists in
# src/. Plain "cp -a" alone would never clean up files a newer build dropped
# or renamed, and a single-file version check would miss resource-only
# changes (e.g. a data/ file edited without recompiling), so this compares
# and syncs the whole payload rather than just the aseprite binary.
sync_install_dir() {
  local src="$1" dst="$2" rel
  mkdir -p "$dst"
  while IFS= read -r -d '' rel; do
    [[ -e "$src/$rel" ]] || rm -rf -- "$dst/$rel"
  done < <(cd "$dst" && find . -mindepth 1 -print0)
  cp -a "$src/." "$dst/"
}

maybe_install_bin() {
  if [[ $NO_INSTALL_BIN -eq 1 || $DRY_RUN -eq 1 ]]; then
    return
  fi

  local src_dir="$BUILD_DIR/bin"
  local src="$src_dir/aseprite"
  if [[ ! -x "$src" ]]; then
    return
  fi

  local dest="$BIN_INSTALL_DIR/aseprite"
  local dest_data="$DATA_INSTALL_DIR/aseprite"
  local already_installed=0
  [[ -x "$dest_data" ]] && already_installed=1

  if [[ $already_installed -eq 1 ]] && diff -rq "$src_dir" "$DATA_INSTALL_DIR" &>/dev/null; then
    INSTALLED_BIN_PATH="$dest"
    return
  fi

  step "Install"

  if [[ $INSTALL_BIN -eq 0 ]]; then
    local prompt="Install the compiled binary to $dest?"
    [[ $already_installed -eq 1 ]] && prompt="Installed binary is outdated. Update $dest?"
    ask_yn "$prompt" Y || { info "Not installing"; return; }
  fi

  # aseprite needs data/, gen/, icudtl.dat alongside the binary at runtime.
  [[ $already_installed -eq 1 ]] && info "Updating existing install at $DATA_INSTALL_DIR"
  mkdir -p "$BIN_INSTALL_DIR"
  sync_install_dir "$src_dir" "$DATA_INSTALL_DIR"
  ln -sf "$dest_data" "$dest"

  if "$dest" --version &>/dev/null; then
    ok "Installed to $DATA_INSTALL_DIR, linked from $dest"
    INSTALLED_BIN_PATH="$dest"
  else
    warn "Installed to $DATA_INSTALL_DIR, linked from $dest, but '$dest --version' failed to run."
  fi

  case ":$PATH:" in
    *":$BIN_INSTALL_DIR:"*) ;;
    *) warn "$BIN_INSTALL_DIR isn't in your PATH. Add it to run 'aseprite' directly." ;;
  esac
}

# ── 9. Optional desktop entry ────────────────────────────────────────
desktop_entry_exists() {
  local data_home="${XDG_DATA_HOME:-$HOME/.local/share}"
  [[ -f "$data_home/applications/aseprite.desktop" ]] && return 0

  local dir
  local IFS=:
  for dir in ${XDG_DATA_DIRS:-/usr/local/share:/usr/share}; do
    [[ -f "$dir/applications/aseprite.desktop" ]] && return 0
  done
  return 1
}

maybe_create_desktop_entry() {
  if [[ $NO_DESKTOP_ENTRY -eq 1 || $DRY_RUN -eq 1 || "$OS_NAME" != linux ]]; then
    return
  fi

  [[ -n "$INSTALLED_BIN_PATH" ]] || return
  desktop_entry_exists && return

  step "Desktop entry"

  if [[ $DESKTOP_ENTRY -eq 0 ]]; then
    ask_yn "Add an app menu entry for Aseprite?" Y || { info "Not adding a desktop entry"; return; }
  fi

  local data_home="${XDG_DATA_HOME:-$HOME/.local/share}"
  local apps_dir="$data_home/applications"
  local icon_theme_dir="$data_home/icons/hicolor"
  local icon_src_dir="$REPO_DIR/data/icons"
  local size have_icon=0

  for size in 16 20 24 28 32 48 64 128 256; do
    [[ -f "$icon_src_dir/ase${size}.png" ]] || continue
    mkdir -p "$icon_theme_dir/${size}x${size}/apps"
    cp "$icon_src_dir/ase${size}.png" "$icon_theme_dir/${size}x${size}/apps/aseprite.png"
    have_icon=1
  done

  mkdir -p "$apps_dir"
  cat > "$apps_dir/aseprite.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=Aseprite
GenericName=Sprite Editor
Comment=Animated sprite editor and pixel art tool
Icon=aseprite
Categories=Graphics;2DGraphics;RasterGraphics
Exec=$INSTALLED_BIN_PATH %U
TryExec=$INSTALLED_BIN_PATH
Terminal=false
StartupNotify=false
StartupWMClass=Aseprite
MimeType=image/bmp;image/gif;image/jpeg;image/png;image/x-pcx;image/x-tga;image/vnd.microsoft.icon;video/x-flic;image/webp;image/x-aseprite;
DESKTOP

  command -v update-desktop-database &>/dev/null && update-desktop-database "$apps_dir" &>/dev/null
  command -v gtk-update-icon-cache &>/dev/null && gtk-update-icon-cache -f -t "$icon_theme_dir" &>/dev/null

  if [[ $have_icon -eq 1 ]]; then
    ok "Created $apps_dir/aseprite.desktop with icon"
  else
    warn "Created $apps_dir/aseprite.desktop, but no icon found under $icon_src_dir"
  fi
}

# ── 10. Optional post-build cleanup ──────────────────────────────────
maybe_delete_repo() {
  if [[ $KEEP_REPO -eq 1 || $DRY_RUN -eq 1 ]]; then
    return
  fi

  step "Cleanup"

  local dirty=0
  if git -C "$REPO_DIR" status --porcelain 2>/dev/null | grep -q .; then
    dirty=1
  fi

  if [[ $DELETE_REPO -eq 1 ]]; then
    if [[ $dirty -eq 1 ]]; then
      warn "$REPO_DIR has uncommitted changes."
      must_confirm "Delete it anyway? Type 'yes' to confirm" || { info "Keeping $REPO_DIR"; return; }
    fi
  else
    if [[ $dirty -eq 1 ]]; then
      warn "$REPO_DIR has uncommitted changes, keeping it. (Use --delete-repo to force.)"
      return
    fi
    ask_yn "Delete the Aseprite source checkout at $REPO_DIR?" N || { info "Keeping $REPO_DIR"; return; }
  fi

  rm -rf "$REPO_DIR"
  ok "Deleted $REPO_DIR"
  info "The compiled binary and cached build/Skia files are untouched (they live under $SELF_DIR)."
}

# ── 11. Health check ───────────────────────────────────────────────────
health_check() {
  echo -e "${BOLD}${M}aseprite-compiler health check${NC}\n"
  local pass=0 fail=0
  hc_ok()   { echo -e "  ${G}✓${NC}  $*"; pass=$((pass+1)); }
  hc_warn() { echo -e "  ${Y}⚠${NC}  $*"; }
  hc_fail() { echo -e "  ${R}✗${NC}  $*"; fail=$((fail+1)); }

  if [[ -n "$REPO_DIR" ]]; then hc_ok "repo: $REPO_DIR"; else hc_fail "repo: not found"; fi

  for c in "${REQUIRED_CMDS[@]}"; do
    command -v "$c" &>/dev/null && hc_ok "tool: $c ($(command -v "$c"))" || hc_fail "tool: $c missing"
  done
  if command -v clang++ &>/dev/null; then hc_ok "compiler: clang++"
  elif command -v g++ &>/dev/null; then hc_ok "compiler: g++ (clang not found; officially recommended but usually works)"
  else hc_fail "compiler: none found"; fi

  if [[ -n "$REPO_DIR" && -f "$REPO_DIR/laf/misc/skia-tag.txt" ]]; then
    hc_ok "submodules: checked out"
  else
    hc_fail "submodules: not checked out"
  fi

  if [[ -n "$SKIA_LIBRARY_DIR" && -d "$SKIA_LIBRARY_DIR" ]]; then
    hc_ok "skia: $SKIA_LIBRARY_DIR"
  else
    hc_warn "skia: not downloaded yet"
  fi

  for name in release debug; do
    local d="$BUILD_ROOT/$name"
    if [[ -x "$d/bin/aseprite" ]]; then
      hc_ok "build ($name): $d/bin/aseprite"
    elif [[ -f "$d/CMakeCache.txt" ]]; then
      hc_warn "build ($name): configured but not built"
    fi
  done

  if [[ -x "$BIN_INSTALL_DIR/aseprite" ]]; then
    hc_ok "installed: $BIN_INSTALL_DIR/aseprite"
  else
    hc_warn "installed: not installed to $BIN_INSTALL_DIR"
  fi

  if desktop_entry_exists; then
    hc_ok "desktop entry: present"
  else
    hc_warn "desktop entry: not created"
  fi

  echo
  if [[ $fail -eq 0 ]]; then ok "All checks passed ($pass OK)"; else warn "$fail check(s) failed, $pass passed"; fi
  return $((fail > 0 ? 1 : 0))
}

# ── Main ───────────────────────────────────────────────────────────────
main() {
  echo -e "${BOLD}${M}"
  echo "  ╔═══════════════════════════════════╗"
  echo "  ║        aseprite-compiler           ║"
  echo "  ╚═══════════════════════════════════╝"
  echo -e "${NC}"

  locate_repo
  detect_platform

  if [[ $HEALTH_ONLY -eq 1 ]]; then
    resolve_skia_quiet() { SKIA_LIBRARY_DIR=""; [[ -f "$REPO_DIR/laf/misc/skia-tag.txt" ]] || return; local t; t=$(cat "$REPO_DIR/laf/misc/skia-tag.txt"); SKIA_LIBRARY_DIR="$DEPS_DIR/skia-$(cut -d- -f1 <<<"$t")/out/Release-$CPU"; }
    resolve_skia_quiet
    health_check
    exit $?
  fi

  ensure_repo_up_to_date
  install_system_deps
  ensure_submodules
  resolve_skia
  configure_build
  run_build

  echo -e "\n${BOLD}${G}================================ DONE ================================${NC}"
  ok "Binary: $BUILD_DIR/bin/aseprite"
  info "Log: $LOG_FILE"

  if [[ $DO_RUN -eq 1 && $DRY_RUN -eq 0 ]]; then
    step "Launching Aseprite"
    "$BUILD_DIR/bin/aseprite" &
  fi

  maybe_install_bin
  maybe_create_desktop_entry
  maybe_delete_repo
}

main
