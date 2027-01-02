#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CURRENT_OS="$(uname -s)"
case "$CURRENT_OS" in
  Linux) BUILD_HOST="linux" ;;
  Darwin) BUILD_HOST="mac" ;;
  *)
    printf 'error: unsupported build host: %s\n' "$CURRENT_OS" >&2
    exit 1
    ;;
esac

TARGET="m68k-amigaos"
REPO_URL="https://github.com/AmigaPorts/m68k-amigaos-gcc"
GCC_REPO_URL="https://github.com/AmigaPorts/gcc"
GENCRC_REPO_URL="https://github.com/mbtaylor1982/gencrc.git"
# amitools with the AmiFUSE work, packaged as amitools-amifuse.
AMITOOLS_REPO_URL="https://github.com/reinauer/amitools.git"
AMITOOLS_REF="Drop_AccessStruct"
AMITOOLS_DIST="amitools-amifuse"
NDK_VERSION="3.2"
# aminet.net goes down now and then. m68k-amigaos-gcc's scripts/sdk-download
# tries the mirrors in AMINET_MIRROR (base URLs, space separated) before it,
# as AmigaPorts' own CI does. Set AMINET_MIRROR to use other mirrors, or to
# an empty string for aminet.net alone.
export AMINET_MIRROR="${AMINET_MIRROR-http://us4.aminet.net/aminet http://de4.aminet.net}"
PREFIX_ROOT="/opt"
DATE_STAMP="${BUILD_DATE:-$(date +%Y%m%d)}"
PREFIX_TEMPLATE=""
if [[ "$BUILD_HOST" == "mac" ]]; then
  WORKDIR="${SCRIPT_DIR}/.mac-build"
else
  WORKDIR="${SCRIPT_DIR}/.linux-build"
fi
JOBS=""
INSTALL_PACKAGES=1
INSTALL_AMITOOLS=1
REUSE_SOURCE=0
RELEASE_TAG=""
RELEASE_TAG_GIVEN=0
# m68k-amigaos gcc thread model from --threads; empty leaves the Makefile's
# default (amigaos).  THREADS is what the GCC version being built gets, which
# make is given: gcc has thread models only from 16.2 on.
THREADS_OPTION=""
THREADS=""
DEFAULT_SYMLINK_VERSION=""
PREFIX_OVERRIDE=""
HOST_CC="${CC:-}"
HOST_CXX="${CXX:-}"
GENCRC_BIN=""
VERSION_SPECS=()
BINUTILS_REF=""
SDK_VERSION="54.25"
SDK_ARCHIVE=""
# --host m68k-amigaos builds a toolchain that runs on AmigaOS itself, a
# Canadian cross that compiles its target libraries with BOOTSTRAP_PREFIX's
# m68k-amigaos cross compiler of the same GCC version.
HOSTED_ON=""
# The hosted tools are compiled for every 68020 and later, with or without an
# FPU: AmigaPorts' -mcpu=68040 -mhard-float would leave out 68020 and 68030
# machines and FPU-less 68LC040s, and GCC uses hardly any floating point.
HOSTED_CPU_FLAGS="-m68020-60 -msoft-float"
BOOTSTRAP_PREFIX=""

APT_PACKAGES=(
  apt-utils
  autoconf
  automake
  bison
  build-essential
  ca-certificates
  curl
  file
  flex
  g++
  gcc
  gettext
  git
  libgmp-dev
  libmpc-dev
  libmpfr-dev
  libncurses-dev
  make
  patch
  perl
  python3
  python3-dev
  python3-pip
  python3-venv
  rsync
  srecord
  texinfo
  wget
  zip
)

BREW_PACKAGES=(
  bash
  wget
  make
  gmp
  mpfr
  libmpc
  flex
  gettext
  gnu-sed
  texinfo
  autoconf
  automake
  bison
  rsync
  srecord
  gperf
  ncurses
  readline
  python
)

usage() {
  local package_option workdir_default

  if [[ "$BUILD_HOST" == "mac" ]]; then
    package_option="  --skip-brew                Do not install Homebrew formulae"
    workdir_default="./.mac-build"
  else
    package_option="  --skip-apt                 Do not install missing Ubuntu packages"
    workdir_default="./.linux-build"
  fi

  cat <<EOF
Usage: ./build.sh [options]

Build Bebbo/AmigaPorts m68k-amigaos-gcc, or the AmigaPorts ppc-amigaos
(AmigaOS 4) toolchain, natively on Linux or macOS using the same high-level
steps as Containerfile.

Defaults:
  target:         m68k-amigaos
  versions:       16.2 (ppc-amigaos: 16.2)
  prefixes:       /opt/amiga-vVERSION-YYYYMMDD
                  (ppc-amigaos: /opt/amiga-ppc-vVERSION-YYYYMMDD)
  NDK:            3.2
  Amiga LTO:      required
  source workdir: ${workdir_default}

Options:
  --target TARGET            m68k-amigaos or ppc-amigaos (default: m68k-amigaos)
  --ndk VERSION              NDK version passed to make (default: 3.2)
  --version VERSION[:BRANCH] Build one version; repeat for multiple versions
                             Known versions: 13.4 -> amiga13.4,
                             6.5.0b -> amiga6, 15.2 -> amiga15.2,
                             16.2 -> amiga16.2
                             (ppc-amigaos: 16.2 -> amiga16.2)
  --binutils-ref REF         ppc-amigaos: AmigaPorts/binutils-gdb ref
                             (default: amiga-2.46 for 16.2)
  --sdk-version VERSION      ppc-amigaos: AmigaOS SDK, 54.16 or 54.25
                             (default: 54.25)
  --sdk-archive PATH         ppc-amigaos: use a local SDK_VERSION.lha instead
                             of downloading it from Hyperion
  --prefix-root DIR          Install under DIR/TEMPLATE (default: /opt)
  --prefix DIR               Install a single requested version into DIR
  --prefix-template TEMPLATE Directory name under --prefix-root.
                             Supports {version} and {date}
                             (default: amiga-v{version}-{date}, or
                             amiga-ppc-v{version}-{date} for ppc-amigaos)
  --date YYYYMMDD            Date stamp for the default prefix template
                             (default: today or BUILD_DATE)
  --workdir DIR              Build workspace (default: ${workdir_default})
  --jobs N                   Parallel make jobs (default: nproc)
  --repo URL                 Main amiga-gcc repository URL
  --release-tag TAG          m68k-amigaos: build the release TAG (such as
                             v16.2-rc21) of the main repository, with every
                             module at its m68k-amigaos-gcc-TAG tag instead of
                             its branch; needs exactly one --version
  --host m68k-amigaos        m68k-amigaos, on Linux: build a toolchain that runs
                             on AmigaOS (68020 or later, FPU optional)
                             instead of on this machine, compiling its target
                             libraries with the cross compiler of
                             --bootstrap-prefix; one
                             --version at a time.  Default prefix template:
                             amiga-native-v{version}-{date}
  --bootstrap-prefix DIR     With --host: the m68k-amigaos cross toolchain of
                             the same GCC version to build with (default: the
                             one whose m68k-amigaos-gcc is on PATH)
  --threads MODEL            m68k-amigaos: gcc thread model, no or amigaos
                             (default: the Makefile's, amigaos), for GCC 16.2
                             and later; older versions build with no.
                             amigaos gives C++ std::thread, std::mutex and
                             per-thread thread_local
  --cc PATH_OR_NAME          Host C compiler (default: gcc; newest gcc-NN on macOS)
  --cxx PATH_OR_NAME         Host C++ compiler (default: g++; newest g++-NN on macOS)
${package_option}
  --skip-amitools            Do not install amitools/Vamos into each prefix
                             (m68k-amigaos only)
  --reuse-source             Reuse existing per-version source trees
                             Generated build directories are reused only when
                             they match the requested prefix
  --link-default VERSION     Create/update /opt/amiga (ppc-amigaos: /opt/amiga-ppc)
                             -> the matching versioned prefix
  -h, --help                 Show this help

Examples:
  ./build.sh
  ./build.sh --date 20260518
  ./build.sh --ndk 3.9 --version 16.2
  ./build.sh --cc gcc-12 --cxx g++-12
  ./build.sh --version 16.2 --prefix /opt/amiga-16.2
  ./build.sh --version 16.2 --release-tag v16.2-rc21
  ./build.sh --version 16.2 --host m68k-amigaos --bootstrap-prefix /opt/amiga-16.2
  ./build.sh --target ppc-amigaos --prefix /opt/amiga-ppc
EOF
}

log() {
  printf '\n==> %s\n' "$*"
}

die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

append_unique_path() {
  local dir="$1"
  if [[ -d "$dir" ]]; then
    case ":${PATH}:" in
      *":${dir}:"*) ;;
      *) PATH="${PATH}:${dir}" ;;
    esac
  fi
}

prepend_unique_path() {
  local dir="$1"
  if [[ -d "$dir" ]]; then
    case ":${PATH}:" in
      *":${dir}:"*) ;;
      *) PATH="${dir}:${PATH}" ;;
    esac
  fi
}

detect_jobs() {
  if [[ -n "$JOBS" ]]; then
    return
  fi

  if [[ "$BUILD_HOST" == "mac" ]]; then
    JOBS="$(sysctl -n hw.ncpu 2>/dev/null || printf '4')"
  else
    JOBS="$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || printf '4')"
  fi
  if [[ -z "$JOBS" || "$JOBS" -lt 1 ]]; then
    JOBS=4
  fi
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --target)
        [[ $# -ge 2 ]] || die "--target requires a value"
        TARGET="$2"
        shift 2
        ;;
      --binutils-ref)
        [[ $# -ge 2 ]] || die "--binutils-ref requires a value"
        BINUTILS_REF="$2"
        shift 2
        ;;
      --sdk-version)
        [[ $# -ge 2 ]] || die "--sdk-version requires a value"
        SDK_VERSION="$2"
        shift 2
        ;;
      --sdk-archive)
        [[ $# -ge 2 ]] || die "--sdk-archive requires a value"
        SDK_ARCHIVE="$2"
        shift 2
        ;;
      --ndk)
        [[ $# -ge 2 ]] || die "--ndk requires a value"
        NDK_VERSION="$2"
        shift 2
        ;;
      --version)
        [[ $# -ge 2 ]] || die "--version requires a value"
        VERSION_SPECS+=("$2")
        shift 2
        ;;
      --release-tag)
        [[ $# -ge 2 ]] || die "--release-tag requires a value"
        RELEASE_TAG="$2"
        RELEASE_TAG_GIVEN=1
        shift 2
        ;;
      --threads)
        [[ $# -ge 2 ]] || die "--threads requires a value"
        THREADS_OPTION="$2"
        shift 2
        ;;
      --host)
        [[ $# -ge 2 ]] || die "--host requires a value"
        HOSTED_ON="$2"
        shift 2
        ;;
      --bootstrap-prefix)
        [[ $# -ge 2 ]] || die "--bootstrap-prefix requires a value"
        BOOTSTRAP_PREFIX="${2%/}"
        shift 2
        ;;
      --prefix-root)
        [[ $# -ge 2 ]] || die "--prefix-root requires a value"
        PREFIX_ROOT="${2%/}"
        shift 2
        ;;
      --prefix)
        [[ $# -ge 2 ]] || die "--prefix requires a value"
        PREFIX_OVERRIDE="${2%/}"
        shift 2
        ;;
      --prefix-template)
        [[ $# -ge 2 ]] || die "--prefix-template requires a value"
        PREFIX_TEMPLATE="$2"
        shift 2
        ;;
      --date)
        [[ $# -ge 2 ]] || die "--date requires a value"
        DATE_STAMP="$2"
        shift 2
        ;;
      --workdir)
        [[ $# -ge 2 ]] || die "--workdir requires a value"
        WORKDIR="${2%/}"
        shift 2
        ;;
      --jobs)
        [[ $# -ge 2 ]] || die "--jobs requires a value"
        JOBS="$2"
        shift 2
        ;;
      --repo)
        [[ $# -ge 2 ]] || die "--repo requires a value"
        REPO_URL="$2"
        shift 2
        ;;
      --cc)
        [[ $# -ge 2 ]] || die "--cc requires a value"
        HOST_CC="$2"
        shift 2
        ;;
      --cxx)
        [[ $# -ge 2 ]] || die "--cxx requires a value"
        HOST_CXX="$2"
        shift 2
        ;;
      --skip-apt)
        [[ "$BUILD_HOST" == "linux" ]] || die "unknown option: $1"
        INSTALL_PACKAGES=0
        shift
        ;;
      --skip-brew)
        [[ "$BUILD_HOST" == "mac" ]] || die "unknown option: $1"
        INSTALL_PACKAGES=0
        shift
        ;;
      --skip-amitools)
        INSTALL_AMITOOLS=0
        shift
        ;;
      --reuse-source)
        REUSE_SOURCE=1
        shift
        ;;
      --link-default)
        [[ $# -ge 2 ]] || die "--link-default requires a version"
        DEFAULT_SYMLINK_VERSION="$2"
        shift 2
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die "unknown option: $1"
        ;;
    esac
  done

  case "$HOSTED_ON" in
    "") [[ -z "$BOOTSTRAP_PREFIX" ]] || die "--bootstrap-prefix is for --host only" ;;
    m68k-amigaos)
      [[ "$TARGET" == "m68k-amigaos" ]] || die "--host is for --target m68k-amigaos only"
      [[ "$BUILD_HOST" == "linux" ]] || die "--host builds on Linux only"
      [[ ${#VERSION_SPECS[@]} -le 1 ]] || die "--host builds one --version at a time"
      [[ -z "$DEFAULT_SYMLINK_VERSION" ]] || die "--link-default is not for --host builds"
      ;;
    *) die "unknown host '${HOSTED_ON}'; use m68k-amigaos" ;;
  esac

  case "$TARGET" in
    m68k-amigaos)
      if [[ ${#VERSION_SPECS[@]} -eq 0 ]]; then
        VERSION_SPECS=("16.2")
      fi
      if [[ -z "$PREFIX_TEMPLATE" && -n "$HOSTED_ON" ]]; then
        PREFIX_TEMPLATE="amiga-native-v{version}-{date}"
      elif [[ -z "$PREFIX_TEMPLATE" ]]; then
        PREFIX_TEMPLATE="amiga-v{version}-{date}"
      fi
      ;;
    ppc-amigaos)
      if [[ ${#VERSION_SPECS[@]} -eq 0 ]]; then
        VERSION_SPECS=("16.2")
      fi
      if [[ -z "$PREFIX_TEMPLATE" ]]; then
        PREFIX_TEMPLATE="amiga-ppc-v{version}-{date}"
      fi
      ;;
    *)
      die "unknown target: ${TARGET} (use m68k-amigaos or ppc-amigaos)"
      ;;
  esac

  if [[ -n "$PREFIX_OVERRIDE" && ${#VERSION_SPECS[@]} -ne 1 ]]; then
    die "--prefix requires exactly one --version"
  fi

  case "$THREADS_OPTION" in
    "") ;;
    no | amigaos)
      [[ "$TARGET" == "m68k-amigaos" ]] || die "--threads is for m68k-amigaos only"
      ;;
    *) die "unknown thread model '${THREADS_OPTION}'; use no or amigaos" ;;
  esac

  if [[ "$RELEASE_TAG_GIVEN" -eq 1 ]]; then
    local release_tag_re='^v[0-9]+(\.[0-9]+)*(-rc[0-9]+)?$' tag_version
    [[ "$RELEASE_TAG" =~ $release_tag_re ]] ||
      die "not a release tag: '${RELEASE_TAG}' (such as v16.2-rc21 or v16.2)"
    [[ "$TARGET" == "m68k-amigaos" ]] || die "--release-tag is for m68k-amigaos only"
    [[ ${#VERSION_SPECS[@]} -eq 1 ]] || die "--release-tag requires exactly one --version"
    [[ "$REUSE_SOURCE" -eq 0 ]] || die "--release-tag builds from a fresh checkout; drop --reuse-source"
    tag_version="${RELEASE_TAG#v}"
    tag_version="${tag_version%%-*}"
    [[ "$(version_from_spec "${VERSION_SPECS[0]}")" == "$tag_version" ]] ||
      die "--version $(version_from_spec "${VERSION_SPECS[0]}") does not match release ${RELEASE_TAG}, which is GCC ${tag_version}"
  fi

}

prefix_for_version() {
  local version="$1"
  local prefix_name="$PREFIX_TEMPLATE"

  prefix_name="${prefix_name//\{version\}/$version}"
  prefix_name="${prefix_name//\{date\}/$DATE_STAMP}"
  printf '%s/%s\n' "$PREFIX_ROOT" "$prefix_name"
}

# The thread model make gets for a GCC version: --threads from 16.2 on.
# Both thread models need gcc's <benaphore.h>, which older versions don't
# have, so they build with THREADS=no.  That is passed even without
# --threads: the Makefile defaults to amigaos since it dropped gcc before
# 16.2, and gcc 13.4's configure doesn't know that thread package.
threads_for_version() {
  local version="$1"

  case "$THREADS_OPTION" in
    "" | amigaos)
      if (( ${version%%.*} >= 16 )); then
        printf '%s\n' "$THREADS_OPTION"
      else
        printf 'no\n'
      fi
      ;;
    *) printf '%s\n' "$THREADS_OPTION" ;;
  esac
}

version_from_spec() {
  printf '%s\n' "${1%%:*}"
}

ndk_for_version() {
  local version="$1"
  : "$version"
  printf '%s\n' "$NDK_VERSION"
}

branch_from_spec() {
  local spec="$1"
  local version

  if [[ "$spec" == *:* ]]; then
    printf '%s\n' "${spec#*:}"
    return
  fi

  version="$(version_from_spec "$spec")"
  if [[ "$TARGET" == "ppc-amigaos" ]]; then
    ppc_gcc_ref_for_version "$version"
    return
  fi
  case "$version" in
    6.5.0b) printf '%s\n' "amiga6" ;;
    13.4) printf '%s\n' "amiga13.4" ;;
    15.2) printf '%s\n' "amiga15.2" ;;
    16.2) printf '%s\n' "amiga16.2" ;;
    *) die "no branch mapping for GCC version ${version}; use --version ${version}:BRANCH" ;;
  esac
}

package_installed() {
  dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q 'install ok installed'
}

ensure_apt() {
  if [[ "$INSTALL_PACKAGES" -eq 0 ]]; then
    log "Skipping Ubuntu package installation"
    return
  fi

  command -v dpkg-query >/dev/null 2>&1 || die "dpkg-query not found"
  command -v apt-get >/dev/null 2>&1 || die "apt-get not found"

  local missing=()
  local package
  for package in "${APT_PACKAGES[@]}"; do
    if ! package_installed "$package"; then
      missing+=("$package")
    fi
  done

  if [[ ${#missing[@]} -gt 0 ]]; then
    log "Installing Ubuntu packages: ${missing[*]}"
    if [[ "$(id -u)" -eq 0 ]]; then
      apt-get update
      DEBIAN_FRONTEND=noninteractive apt-get -y install "${missing[@]}"
    elif command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
      sudo apt-get update
      sudo DEBIAN_FRONTEND=noninteractive apt-get -y install "${missing[@]}"
    else
      die "missing Ubuntu packages: ${missing[*]}. Install them with: sudo apt-get install ${missing[*]}"
    fi
  else
    log "Ubuntu packages already installed"
  fi
}

brew_prefix() {
  brew --prefix "$1" 2>/dev/null || true
}

ensure_brew() {
  command -v brew >/dev/null 2>&1 || die "Homebrew is required. Install it from https://brew.sh/ first."

  if [[ "$INSTALL_PACKAGES" -eq 0 ]]; then
    log "Skipping Homebrew package installation"
    return
  fi

  local missing=()
  local package
  for package in "${BREW_PACKAGES[@]}"; do
    if ! brew list --formula "$package" >/dev/null 2>&1; then
      missing+=("$package")
    fi
  done

  if [[ ${#missing[@]} -gt 0 ]]; then
    log "Installing Homebrew packages: ${missing[*]}"
    brew install "${missing[@]}"
  else
    log "Homebrew packages already installed"
  fi

  ensure_host_gcc_brew
}

ensure_host_gcc_brew() {
  if [[ -n "$HOST_CC" && -n "$HOST_CXX" ]]; then
    return
  fi

  if command -v gcc-15 >/dev/null 2>&1 && command -v g++-15 >/dev/null 2>&1; then
    return
  fi

  if brew info --formula gcc@15 >/dev/null 2>&1; then
    if ! brew list --formula gcc@15 >/dev/null 2>&1; then
      log "Installing Homebrew gcc@15"
      brew install gcc@15
    fi
    return
  fi

  if ! brew list --formula gcc >/dev/null 2>&1; then
    log "gcc@15 formula not available; installing Homebrew gcc"
    brew install gcc
  fi
}

add_brew_flags() {
  local prefix="$1"
  if [[ -n "$prefix" && -d "$prefix" ]]; then
    export CPPFLAGS="-I${prefix}/include ${CPPFLAGS}"
    export LDFLAGS="-L${prefix}/lib ${LDFLAGS}"
    if [[ -d "${prefix}/lib/pkgconfig" ]]; then
      export PKG_CONFIG_PATH="${prefix}/lib/pkgconfig${PKG_CONFIG_PATH:+:${PKG_CONFIG_PATH}}"
    fi
  fi
}

configure_macos_tools() {
  local brew_root bash_prefix bison_prefix flex_prefix gettext_prefix gnu_sed_prefix
  local make_prefix texinfo_prefix gcc15_prefix gcc_prefix gmp_prefix mpfr_prefix mpc_prefix
  local ncurses_prefix readline_prefix

  brew_root="$(brew --prefix)"
  bash_prefix="$(brew_prefix bash)"
  bison_prefix="$(brew_prefix bison)"
  flex_prefix="$(brew_prefix flex)"
  gettext_prefix="$(brew_prefix gettext)"
  gnu_sed_prefix="$(brew_prefix gnu-sed)"
  make_prefix="$(brew_prefix make)"
  texinfo_prefix="$(brew_prefix texinfo)"
  gcc15_prefix="$(brew_prefix gcc@15)"
  gcc_prefix="$(brew_prefix gcc)"
  gmp_prefix="$(brew_prefix gmp)"
  mpfr_prefix="$(brew_prefix mpfr)"
  mpc_prefix="$(brew_prefix libmpc)"
  ncurses_prefix="$(brew_prefix ncurses)"
  readline_prefix="$(brew_prefix readline)"

  prepend_unique_path "${make_prefix}/libexec/gnubin"
  # m68k-amigaos-gcc's Makefile works with BSD sed; the ppc-amigaos build
  # runs binutils' and GCC's own makefiles, and keeps GNU sed.
  if [[ "$TARGET" == "ppc-amigaos" ]]; then
    prepend_unique_path "${gnu_sed_prefix}/libexec/gnubin"
  fi
  prepend_unique_path "${bison_prefix}/bin"
  prepend_unique_path "${flex_prefix}/bin"
  prepend_unique_path "${gettext_prefix}/bin"
  prepend_unique_path "${texinfo_prefix}/bin"
  prepend_unique_path "${gcc_prefix}/bin"
  prepend_unique_path "${gcc15_prefix}/bin"
  prepend_unique_path "${brew_root}/bin"
  append_unique_path "${brew_root}/sbin"
  export PATH

  export CPPFLAGS="${CPPFLAGS:-}"
  export LDFLAGS="${LDFLAGS:-}"
  export PKG_CONFIG_PATH="${PKG_CONFIG_PATH:-}"
  add_brew_flags "$gmp_prefix"
  add_brew_flags "$mpfr_prefix"
  add_brew_flags "$mpc_prefix"
  add_brew_flags "$ncurses_prefix"
  add_brew_flags "$readline_prefix"

  if [[ -n "$gettext_prefix" ]]; then
    export ACLOCAL_PATH="${gettext_prefix}/share/aclocal${ACLOCAL_PATH:+:${ACLOCAL_PATH}}"
  fi

  if [[ -z "$HOST_CC" ]]; then
    HOST_CC="$(find_host_compiler gcc)"
  fi

  if [[ -z "$HOST_CXX" ]]; then
    HOST_CXX="$(find_host_compiler g++)"
  fi

  verify_host_compiler "$HOST_CC" "C" "--cc"
  verify_host_compiler "$HOST_CXX" "C++" "--cxx"
  log "Using host compilers: CC=${HOST_CC} CXX=${HOST_CXX}"

  export CC="$HOST_CC"
  export CXX="$HOST_CXX"

  if command -v gmake >/dev/null 2>&1; then
    MAKE_BIN="$(command -v gmake)"
  else
    MAKE_BIN="$(command -v make)"
  fi
  [[ -n "$MAKE_BIN" ]] || die "make/gmake not found"

  if [[ -x "${brew_root}/bin/bash" ]]; then
    MAKE_SHELL="${brew_root}/bin/bash"
  elif [[ -n "$bash_prefix" && -x "${bash_prefix}/bin/bash" ]]; then
    MAKE_SHELL="${bash_prefix}/bin/bash"
  else
    die "Homebrew bash not found"
  fi
  export MAKE_SHELL

  PATCH_BIN="$(command -v gpatch || command -v patch || true)"
  [[ -n "$PATCH_BIN" ]] || die "patch not found"
  export PATCH_BIN

  command -v git >/dev/null 2>&1 || die "git not found"
  command -v curl >/dev/null 2>&1 || die "curl not found"
  command -v python3 >/dev/null 2>&1 || die "python3 not found"

  export GIT_CONFIG_COUNT=1
  export GIT_CONFIG_KEY_0=pull.rebase
  export GIT_CONFIG_VALUE_0=false
}

configure_linux_tools() {
  HOST_CC="${HOST_CC:-gcc}"
  HOST_CXX="${HOST_CXX:-g++}"

  verify_host_compiler "$HOST_CC" "C" "--cc"
  verify_host_compiler "$HOST_CXX" "C++" "--cxx"
  log "Using host compilers: CC=${HOST_CC} CXX=${HOST_CXX}"

  export CC="$HOST_CC"
  export CXX="$HOST_CXX"

  MAKE_BIN="$(command -v make || true)"
  [[ -n "$MAKE_BIN" ]] || die "make not found"

  MAKE_SHELL="$(command -v bash || true)"
  [[ -n "$MAKE_SHELL" ]] || die "bash not found"
  export MAKE_SHELL

  PATCH_BIN="$(command -v patch || true)"
  [[ -n "$PATCH_BIN" ]] || die "patch not found"
  export PATCH_BIN

  command -v git >/dev/null 2>&1 || die "git not found"
  command -v curl >/dev/null 2>&1 || die "curl not found"
  # m68k-amigaos-gcc's Makefile builds with MAKEINFO=true; in the ppc-amigaos
  # build, binutils and GCC may regenerate their manuals.
  if [[ "$TARGET" == "ppc-amigaos" ]]; then
    command -v makeinfo >/dev/null 2>&1 || die "makeinfo not found; install the texinfo package"
  fi
  command -v srec_cat >/dev/null 2>&1 || die "srec_cat not found; install the srecord package"
  command -v python3 >/dev/null 2>&1 || die "python3 not found"
  command -v perl >/dev/null 2>&1 || die "perl not found"

  export GIT_CONFIG_COUNT=1
  export GIT_CONFIG_KEY_0=pull.rebase
  export GIT_CONFIG_VALUE_0=false
}

find_host_compiler() {
  local base="$1"
  local candidate
  local option

  if [[ "$base" == "gcc" ]]; then
    option="--cc"
  else
    option="--cxx"
  fi

  for candidate in "${base}-15" "${base}-16" "${base}-14" "${base}-13" "${base}-12" "$base"; do
    if command -v "$candidate" >/dev/null 2>&1 && is_gnu_compiler "$candidate"; then
      printf '%s\n' "$candidate"
      return
    fi
  done

  if [[ "$BUILD_HOST" == "mac" ]]; then
    die "no GNU ${base} compiler found; install gcc@15/Homebrew gcc or pass ${option}"
  fi
  die "no GNU ${base} compiler found; install gcc/g++ or pass ${option}"
}

is_gnu_compiler() {
  local compiler="$1"
  local first_line

  first_line="$("$compiler" --version 2>/dev/null | head -n 1 || true)"
  if [[ "$BUILD_HOST" == "mac" ]]; then
    [[ "$first_line" == *"GCC"* || "$first_line" == *"Free Software Foundation"* || "$first_line" == *"gcc"* ]]
  else
    [[ "$first_line" == *"GCC"* || "$first_line" == *"Free Software Foundation"* || "$first_line" == *"gcc"* || "$first_line" == *"g++"* ]]
  fi
}

verify_host_compiler() {
  local compiler="$1"
  local label="$2"
  local option="$3"

  command -v "$compiler" >/dev/null 2>&1 || die "${label} compiler not found: ${compiler}"
  is_gnu_compiler "$compiler" || die "${label} compiler is not GNU GCC: ${compiler}; pass ${option}"
}

install_amitools() {
  local prefix="$1"

  if [[ "$INSTALL_AMITOOLS" -eq 0 ]]; then
    log "Skipping amitools installation"
    return
  fi

  local venv="${prefix}/libexec/amitools"
  local tool

  log "Installing amitools with Vamos support into ${venv}"
  mkdir -p "${prefix}/libexec" "${prefix}/bin"
  python3 -m venv "$venv"
  "${venv}/bin/python" -m pip install -U pip
  # A prefix built before the switch has upstream amitools and machine68k,
  # which install the same modules as their amifuse packages.
  "${venv}/bin/python" -m pip uninstall -y amitools machine68k
  "${venv}/bin/python" -m pip install -U \
    "${AMITOOLS_DIST}[vamos] @ git+${AMITOOLS_REPO_URL}@${AMITOOLS_REF}"

  while IFS= read -r tool; do
    [[ -n "$tool" ]] || continue
    [[ -x "${venv}/bin/${tool}" ]] \
      || die "missing amitools entry point: ${venv}/bin/${tool}"
    ln -sfn "../libexec/amitools/bin/${tool}" "${prefix}/bin/${tool}"
  done < <(
    "${venv}/bin/python" -c '
import sys
from importlib.metadata import distribution
for entry_point in distribution(sys.argv[1]).entry_points:
    if entry_point.group == "console_scripts":
        print(entry_point.name)
' "$AMITOOLS_DIST"
  )

  prepend_unique_path "${venv}/bin"
  export PATH
}

ensure_prefix_writable() {
  local prefix="$1"
  if [[ -d "$prefix" && -w "$prefix" ]]; then
    return
  fi

  log "Preparing writable prefix ${prefix}"
  if [[ "$BUILD_HOST" == "mac" ]]; then
    sudo mkdir -p "$prefix"
    sudo chown -R "$(id -u):$(id -g)" "$prefix"
    [[ -w "$prefix" ]] || die "prefix is not writable: ${prefix}"
    return
  fi

  if [[ "$(id -u)" -eq 0 ]]; then
    mkdir -p "$prefix"
    chown -R "$(id -u):$(id -g)" "$prefix"
  elif command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
    sudo mkdir -p "$prefix"
    sudo chown -R "$(id -u):$(id -g)" "$prefix"
  else
    die "prefix is not writable: ${prefix}. Create it and chown it to $(id -un), or choose a writable --prefix-root"
  fi

  [[ -w "$prefix" ]] || die "prefix is not writable: ${prefix}"
}

safe_remove_source() {
  local src="$1"

  [[ -n "$src" ]] || die "empty source path"
  [[ "$src" != "/" ]] || die "refusing to remove /"

  if [[ -d "$src" ]]; then
    rm -rf "$src"
  fi
}

warn_if_reused_checkout_stale() {
  local src="$1"
  local label="$2"
  local upstream_ref local_revision upstream_revision

  (
    cd "$src"

    if ! git fetch --quiet --depth 1 origin; then
      printf 'warning: could not check whether the reused %s checkout is current: %s\n' \
        "$label" "$src" >&2
      return
    fi

    upstream_ref="$(git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null || true)"
    if [[ -z "$upstream_ref" ]]; then
      printf 'warning: reused %s checkout has no tracked upstream revision: %s\n' \
        "$label" "$src" >&2
      return
    fi

    local_revision="$(git rev-parse HEAD)"
    upstream_revision="$(git rev-parse "$upstream_ref")"
    if [[ "$local_revision" != "$upstream_revision" ]]; then
      printf 'warning: reused %s checkout is not current (%s != %s): %s\n' \
        "$label" "${local_revision:0:12}" "${upstream_revision:0:12}" "$src" >&2
      printf 'warning: rerun without --reuse-source to build from a fresh checkout\n' >&2
    fi
  )
}

prepare_source() {
  local version="$1"
  local src="$2"

  if [[ "$REUSE_SOURCE" -eq 0 ]]; then
    safe_remove_source "$src"
  fi

  if [[ ! -d "${src}/.git" ]]; then
    log "Cloning ${REPO_URL}${RELEASE_TAG:+ at ${RELEASE_TAG}} for GCC ${version}"
    mkdir -p "$(dirname "$src")"
    git clone --depth 1 ${RELEASE_TAG:+--branch "$RELEASE_TAG"} "$REPO_URL" "$src"
    # Before v16.2-rc18 there is no scripts/checkout, and make v ignores
    # ref= and leaves every module at its branch head.
    if [[ -n "$RELEASE_TAG" && ! -x "${src}/scripts/checkout" ]]; then
      die "release ${RELEASE_TAG} predates scripts/checkout, which make v needs; use v16.2-rc18 or later"
    fi
    if [[ -n "$RELEASE_TAG" ]] && ! grep -q '^flexcat:' "${src}/Makefile"; then
      die "release ${RELEASE_TAG} predates make flexcat; use v16.2-rc27 or later"
    fi
  else
    log "Reusing source tree ${src}"
    warn_if_reused_checkout_stale "$src" "amiga-gcc"
  fi
}

prepare_gencrc() {
  local src="${WORKDIR}/gencrc"

  if [[ "$REUSE_SOURCE" -eq 0 ]]; then
    safe_remove_source "$src"
  fi

  if [[ ! -d "${src}/.git" ]]; then
    log "Cloning gencrc"
    mkdir -p "$WORKDIR"
    git clone --depth 1 "$GENCRC_REPO_URL" "$src"
  else
    log "Reusing gencrc source tree ${src}"
    warn_if_reused_checkout_stale "$src" "gencrc"
  fi

  # gencrc uses the non-standard uint typedef supplied by some Unix libc
  # implementations. Use the equivalent standard C type so it also builds on
  # macOS, where that typedef is not available.
  if grep -qw 'uint' "${src}/gencrc.c"; then
    perl -pi -e 's/\buint\b/unsigned int/g' "${src}/gencrc.c"
  fi
  if grep -qw 'uint' "${src}/gencrc.c"; then
    die "failed to replace non-standard uint typedef in ${src}/gencrc.c"
  fi

  log "Building gencrc"
  (
    cd "$src"
    "$MAKE_BIN" -j "$JOBS" CC="$HOST_CC" SHELL="$MAKE_SHELL"
  )

  GENCRC_BIN="${src}/gencrc"
  [[ -x "$GENCRC_BIN" ]] || die "gencrc build did not produce ${GENCRC_BIN}"
}

install_gencrc() {
  local prefix="$1"

  [[ -x "$GENCRC_BIN" ]] || die "gencrc has not been built"
  log "Installing gencrc into ${prefix}/bin"
  mkdir -p "${prefix}/bin"
  install -m 755 "$GENCRC_BIN" "${prefix}/bin/gencrc"
}

build_dir_has_foreign_amiga_prefix() {
  local build="$1"
  local prefix="$2"
  local file

  while IFS= read -r file; do
    if LC_ALL=C grep -E "(^|[[:space:]'])--prefix=/opt/amiga-|^(prefix|exec_prefix|libdir|tooldir|includedir)[[:space:]]*=[[:space:]]*/opt/amiga-" "$file" \
        | grep -Fv -- "$prefix" >/dev/null 2>&1; then
      return 0
    fi
  done < <(find "$build" \( -name config.log -o -name config.status -o -name Makefile \) -type f 2>/dev/null)

  return 1
}

reset_variant_build_dir() {
  local src="$1"
  local prefix="$2"
  local build="${src}/build-$(uname -s)-m68k-amigaos"
  local stamp="${build}/.build_${BUILD_HOST}_variant"
  local stamp_text

  [[ "$REUSE_SOURCE" -eq 1 ]] || return 0

  # A build with another thread model can't be reused: gcc's configure
  # doesn't rerun when THREADS changes.
  stamp_text="$(printf 'prefix=%s' "$prefix")"
  if [[ -n "$THREADS" && "$THREADS" != no ]]; then
    stamp_text+=$'\n'"threads=${THREADS}"
  fi
  if [[ -f "$stamp" && "$(cat "$stamp")" == "$stamp_text" ]]; then
    return
  fi

  if [[ -d "$build" ]]; then
    if [[ -f "$stamp" ]] || build_dir_has_foreign_amiga_prefix "$build" "$prefix"; then
      log "Removing generated build directory for ${prefix}"
      safe_remove_source "$build"
    fi
  fi

  mkdir -p "$build"
  printf '%s\n' "$stamp_text" > "$stamp"
}

apply_patch_file() {
  local dir="$1"
  local patch_file="$2"
  local reverse_output

  [[ -d "$dir" ]] || die "patch directory does not exist: ${dir}"
  [[ -f "$patch_file" ]] || die "missing patch file: ${patch_file}"

  if reverse_output="$(
    cd "$dir"
    "$PATCH_BIN" --reverse --force --dry-run --batch -p1 \
      -i "$patch_file" 2>&1
  )"; then
    case "$reverse_output" in
      *"Ignoring -R"*|*"Unreversed"*) ;;
      *)
        log "Patch already applied: ${patch_file}"
        return
        ;;
    esac
  fi

  if (
    cd "$dir"
    "$PATCH_BIN" --forward --dry-run --batch -p1 -i "$patch_file" >/dev/null 2>&1
    "$PATCH_BIN" --forward --batch -p1 -i "$patch_file"
  ); then
    return
  fi

  die "failed to apply patch: ${patch_file}"
}

verify_amiga_lto() {
  local src="$1"
  local makefile="${src}/Makefile"
  local enabled_pattern='^[[:space:]]*CONFIG_BINUTILS[[:space:]]*[+?:]?=[^#]*--enable-plugins([[:space:]]|$)'

  [[ -f "$makefile" ]] || die "missing source Makefile: ${makefile}"

  log "Verifying Amiga HUNK LTO support"
  grep -qE "$enabled_pattern" "$makefile" \
    || die "binutils plugin support is not enabled in ${makefile}"
}

verify_default_libstubs_archive() {
  local prefix="$1"
  local installed="${prefix}/m68k-amigaos/lib/libstubs.a"
  local ar="${prefix}/bin/m68k-amigaos-ar"
  local nm="${prefix}/bin/m68k-amigaos-nm"
  local first_member

  [[ -f "$installed" ]] || die "installed libstubs archive missing: ${installed}"
  if command -v file >/dev/null 2>&1; then
    if ! file "$installed" | grep 'AmigaOS object/library data' >/dev/null; then
      first_member="$("$ar" t "$installed" | sed -n '1p')"
      [[ -n "$first_member" ]] \
        || die "installed libstubs archive has no members: ${installed}"
      "$ar" p "$installed" "$first_member" | file - \
        | grep 'AmigaOS object/library data' >/dev/null \
        || die "installed libstubs archive has non-HUNK members: ${installed}"
    fi
  fi
  "$nm" "$installed" | grep ' _DOSBase$' >/dev/null \
    || die "installed libstubs archive does not expose _DOSBase"
}

# THREADS goes to every make, so that no step rebuilds gcc with another
# thread model.
make_amiga() {
  local src="$1"
  shift

  (
    cd "$src"
    "$MAKE_BIN" "$@" ${THREADS:+THREADS="$THREADS"} SHELL="$MAKE_SHELL"
  )
}

make_amiga_parallel() {
  local src="$1"
  shift

  (
    cd "$src"
    "$MAKE_BIN" -j "$JOBS" "$@" ${THREADS:+THREADS="$THREADS"} SHELL="$MAKE_SHELL"
  )
}

build_gcc_version() {
  local spec="$1"
  local version branch prefix src ndk

  version="$(version_from_spec "$spec")"
  branch="$(branch_from_spec "$spec")"
  [[ -n "$version" ]] || die "empty version in ${spec}"
  [[ -n "$branch" ]] || die "empty branch in ${spec}"
  ndk="$(ndk_for_version "$version")"

  if [[ -n "$PREFIX_OVERRIDE" ]]; then
    prefix="$PREFIX_OVERRIDE"
  else
    prefix="$(prefix_for_version "$version")"
  fi
  src="${WORKDIR}/amiga-gcc-${version}"

  THREADS="$(threads_for_version "$version")"
  log "Building GCC ${version} (${RELEASE_TAG:+release ${RELEASE_TAG}, not branch }${branch}) with NDK ${ndk}${THREADS:+, THREADS=${THREADS}}"
  if [[ -n "$THREADS_OPTION" && "$THREADS" != "$THREADS_OPTION" ]]; then
    log "GCC ${version} has no thread models before 16.2: building it with THREADS=no"
  fi
  ensure_prefix_writable "$prefix"
  install_amitools "$prefix"
  prepare_source "$version" "$src"

  log "Building and installing GCC ${version} into ${prefix}"
  if [[ -n "$RELEASE_TAG" ]]; then
    # release-tag tags every module m68k-amigaos-gcc-TAG; make update then
    # fetches each one at that tag
    make_amiga "$src" v ref="m68k-amigaos-gcc-${RELEASE_TAG}"
  else
    make_amiga "$src" branch branch="$branch" mod=gcc
  fi
  make_amiga "$src" update NDK="$ndk" PREFIX="$prefix"
  reset_variant_build_dir "$src" "$prefix"
  verify_amiga_lto "$src"
  make_amiga_parallel "$src" all NDK="$ndk" PREFIX="$prefix"

  # target libraries, one copy per multilib
  log "Installing zlib, libpng and freetype for GCC ${version}"
  # A host ranlib can leave a zero-member archive while returning success.
  # Recreate zlib so a failed build cannot be reused as up to date.
  make_amiga "$src" clean-zlib
  make_amiga_parallel "$src" zlib libpng libfreetype2 \
    NDK="$ndk" PREFIX="$prefix" RANLIB=m68k-amigaos-ranlib
  verify_default_libstubs_archive "$prefix"

  log "Installing SDKs and FlexCat for GCC ${version}"
  make_amiga_parallel "$src" all-sdk flexcat NDK="$ndk" PREFIX="$prefix"

  build_vlink_and_vbcc "$src" "$prefix" "$ndk"
  ppc_install_vasm "$prefix"
  install_gencrc "$prefix"
  verify_prefix "$prefix"
}

# The m68k-amigaos cross toolchain a --host build compiles its target
# libraries with: --bootstrap-prefix, or the one whose gcc is on PATH.  It
# must be the GCC version being built.  Its lha, built for this machine,
# unpacks the NDK and vbcc archives.
resolve_bootstrap_prefix() {
  local version="$1"
  local gcc full

  if [[ -z "$BOOTSTRAP_PREFIX" ]]; then
    gcc="$(command -v m68k-amigaos-gcc || true)"
    [[ -n "$gcc" ]] ||
      die "--host needs an m68k-amigaos cross toolchain: pass --bootstrap-prefix or put its bin on PATH"
    BOOTSTRAP_PREFIX="$(cd "$(dirname "$(readlink -f "$gcc")")/.." && pwd)"
  fi
  gcc="${BOOTSTRAP_PREFIX}/bin/m68k-amigaos-gcc"
  [[ -x "$gcc" ]] || die "no m68k-amigaos-gcc in ${BOOTSTRAP_PREFIX}/bin"
  [[ "$("$gcc" -dumpmachine)" == m68k-amigaos ]] || die "${gcc} does not target m68k-amigaos"
  full="$("$gcc" -dumpfullversion)"
  [[ "$full" == "$version" || "$full" == "$version".* ]] ||
    die "the bootstrap ${gcc} is GCC ${full}, not ${version}"

  LHA_FOR_BUILD="${BOOTSTRAP_PREFIX}/bin/lha"
  if [[ ! -x "$LHA_FOR_BUILD" ]]; then
    LHA_FOR_BUILD="$(command -v lha || true)"
    [[ -n "$LHA_FOR_BUILD" ]] || die "no lha in ${BOOTSTRAP_PREFIX}/bin or on PATH"
  fi
  log "Bootstrapping with ${BOOTSTRAP_PREFIX} (GCC ${full})"
}

# A toolchain that runs on AmigaOS, built as AmigaPorts' AmigaOS hosted
# package is: GCC, binutils, the C libraries and the SDKs.  Not vbcc, vlink,
# zlib, libpng or the helpers that run on the build machine (amitools,
# gencrc, vasmppc).
build_hosted_version() {
  local spec="$1"
  local version branch prefix src ndk

  version="$(version_from_spec "$spec")"
  branch="$(branch_from_spec "$spec")"
  [[ -n "$version" ]] || die "empty version in ${spec}"
  [[ -n "$branch" ]] || die "empty branch in ${spec}"
  ndk="$(ndk_for_version "$version")"

  if [[ -n "$PREFIX_OVERRIDE" ]]; then
    prefix="$PREFIX_OVERRIDE"
  else
    prefix="$(prefix_for_version "$version")"
  fi
  src="${WORKDIR}/amiga-gcc-${version}-${HOSTED_ON}"

  THREADS="$(threads_for_version "$version")"
  log "Building GCC ${version} hosted on ${HOSTED_ON} (${RELEASE_TAG:+release ${RELEASE_TAG}, not branch }${branch}) with NDK ${ndk}${THREADS:+, THREADS=${THREADS}}"
  resolve_bootstrap_prefix "$version"
  ensure_prefix_writable "$prefix"
  prepare_source "$version" "$src"

  # The Makefile compiles the tools with CC and CXX for HOST, the target
  # libraries with HOST_TOOL_PREFIX's cross tools, and what runs during the
  # build with this machine's compilers.
  export HOST="$HOSTED_ON"
  export HOST_TOOL_PREFIX="${BOOTSTRAP_PREFIX}/bin/m68k-amigaos-"
  export CC="${HOST_TOOL_PREFIX}gcc"
  export CXX="${HOST_TOOL_PREFIX}g++"
  export BUILD_CC="$HOST_CC" BUILD_CXX="$HOST_CXX"
  export CC_FOR_BUILD="$HOST_CC" CXX_FOR_BUILD="$HOST_CXX"
  export LHA_FOR_BUILD

  # libnix keeps the soft-float arithmetic (__divdf3 and the rest, which use
  # the AmigaOS IEEE libraries and through them an FPU if there is one) in
  # libm, which upstream's hard-float links never needed.  The driver's lib
  # spec repeats a -lm anywhere on the command line after the objects.
  local cpu=(HOST_CPU_FLAGS="$HOSTED_CPU_FLAGS"
    HOST_LINK_FLAGS='$(HOST_CPU_FLAGS) $(HOST_CRT_FLAGS) -lm')

  log "Building and installing GCC ${version} for ${HOSTED_ON} (${HOSTED_CPU_FLAGS}) into ${prefix}"
  if [[ -n "$RELEASE_TAG" ]]; then
    make_amiga "$src" v ref="m68k-amigaos-gcc-${RELEASE_TAG}"
  else
    make_amiga "$src" branch branch="$branch" mod=gcc
  fi
  make_amiga "$src" update NDK="$ndk" PREFIX="$prefix"
  verify_amiga_lto "$src"
  # GMP, MPFR and MPC, built in GCC's tree for HOST
  make_amiga "$src" gcc-prerequisites NDK="$ndk" PREFIX="$prefix" "${cpu[@]}"
  make_amiga_parallel "$src" all NDK="$ndk" PREFIX="$prefix" "${cpu[@]}"
  # four at a time, as AmigaPorts' own hosted build installs them
  make_amiga "$src" -j 4 all-sdk NDK="$ndk" PREFIX="$prefix" "${cpu[@]}"

  # The CPU flags replaced AmigaPorts' 68040 ones all the way to GCC's
  # configure.
  grep -q -e "^CFLAGS = .*${HOSTED_CPU_FLAGS}" "$src"/build-*/gcc/Makefile ||
    die "GCC for ${HOSTED_ON} was not compiled with ${HOSTED_CPU_FLAGS}"
  ! grep -q -e '^CFLAGS = .*-mhard-float' "$src"/build-*/gcc/Makefile ||
    die "GCC for ${HOSTED_ON} was compiled with -mhard-float"

  verify_hosted_prefix "$prefix"
}

# The hosted tools are AmigaOS executables.  With the bootstrap's Vamos they
# also run: each reports its version, and cc1 and as turn a C function into
# an AmigaOS object.  cc1 and as run directly, because under Vamos the
# driver doesn't find its libexec directory and can't start cc1.
# With the host the same as the target, binutils installs as and ld without
# the m68k-amigaos- prefix; GCC installs its drivers under both names.
verify_hosted_prefix() (
  local prefix="$1"
  local vamos="${BOOTSTRAP_PREFIX}/bin/vamos"
  local cc1 tool out tmpdir
  local run=("$vamos" -C 68020 -H disable -m 262144 -s 2048 --)

  log "Verifying ${prefix}"
  cc1="$(find "${prefix}/libexec/gcc/m68k-amigaos" -name cc1 -type f | head -n 1)"
  [[ -n "$cc1" ]] || die "missing cc1 in ${prefix}"
  for tool in m68k-amigaos-gcc m68k-amigaos-g++ as ld; do
    tool="${prefix}/bin/${tool}"
    [[ -f "$tool" ]] || die "missing ${tool}"
    file "$tool" | grep -q 'AmigaOS loadseg' || die "not an AmigaOS executable: ${tool}"
  done
  file "$cc1" | grep -q 'AmigaOS loadseg' || die "not an AmigaOS executable: ${cc1}"
  for tool in m68k-amigaos/lib/libstubs.a m68k-amigaos/lib/libamiga.a \
      m68k-amigaos/ndk-include/exec/types.h; do
    [[ -f "${prefix}/${tool}" ]] || die "missing ${tool} in ${prefix}"
  done
  compgen -G "${prefix}/lib/gcc/m68k-amigaos/*/libgcc.a" >/dev/null ||
    die "missing libgcc.a in ${prefix}"

  if [[ ! -x "$vamos" ]]; then
    log "No Vamos in ${BOOTSTRAP_PREFIX}: not running the hosted tools"
    return
  fi
  for tool in m68k-amigaos-gcc m68k-amigaos-g++ as ld; do
    out="$("${run[@]}" "${prefix}/bin/${tool}" --version </dev/null 2>/dev/null)" ||
      die "${tool} --version fails under Vamos"
    [[ -n "$out" ]] || die "${tool} --version prints nothing under Vamos"
    printf '  %s\n' "${out%%$'\n'*}"
  done

  tmpdir=$(mktemp -d)
  trap 'rm -rf "$tmpdir"' EXIT
  # Relative names: libnix passes /tmp/... to AmigaDOS, where a leading /
  # is the parent directory.
  cd "$tmpdir"
  printf 'int sq(int x) { return x * x; }\n' > sq.c
  "${run[@]}" "$cc1" -quiet -O2 sq.c -o sq.s </dev/null ||
    die "cc1 fails under Vamos"
  grep -q '^_sq:' sq.s || die "cc1 under Vamos did not compile sq()"
  "${run[@]}" "${prefix}/bin/as" sq.s -o sq.o </dev/null ||
    die "as fails under Vamos"
  file sq.o | grep -q 'AmigaOS object' || die "as under Vamos did not make an AmigaOS object"
  printf '  cc1 and as compile under Vamos\n'
)

# make vlink also installs vbcc's target files and its configs, which vc finds
# next to itself in bin.
build_vlink_and_vbcc() {
  local src="$1"
  local prefix="$2"
  local ndk="$3"

  log "Building vlink and vbcc for ${prefix}"
  make_amiga_parallel "$src" vlink vbcc NDK="$ndk" PREFIX="$prefix"
}

verify_vbcc() (
  local prefix="$1"
  local config tmpdir

  [[ -x "${prefix}/bin/vc" ]] || die "missing VBCC driver in ${prefix}"
  for config in vc.config aos68k aos68km aos68kr kick13.config; do
    [[ -f "${prefix}/bin/${config}" ]] || die "missing VBCC config ${config} in ${prefix}"
  done

  log "Verifying VBCC compilation and linking with each config"
  tmpdir=$(mktemp -d)
  trap 'rm -rf "$tmpdir"' EXIT
  cd "$tmpdir"
  printf 'int main(void) { return 0; }\n' > hello.c
  # The configs name their tools by path: nothing may come from PATH or VBCC.
  unset VBCC
  PATH=/usr/bin:/bin
  for config in "" +aos68k +aos68km +aos68kr +kick13; do
    "${prefix}/bin/vc" ${config:+"$config"} -c hello.c -o hello.o
    "${prefix}/bin/vc" ${config:+"$config"} hello.o -o hello
    [[ -s hello ]] || die "VBCC ${config:-default} did not produce an executable"
    rm -f hello hello.o
  done
)

# With the amigaos thread model, C++ threads link without -lpthread, for
# nix20 and newlib.  Not with clib2, which has no sysconf()
# (AmigaPorts/m68k-amigaos-gcc#316).
verify_threads() (
  local prefix="$1"
  local tmpdir crt

  "${prefix}/bin/m68k-amigaos-g++" -v 2>&1 | grep -q "^Thread model: ${THREADS}\$" \
    || die "${prefix} was not built with the ${THREADS} thread model"

  tmpdir=$(mktemp -d)
  trap 'rm -rf "$tmpdir"' EXIT
  cat > "${tmpdir}/threads.cc" <<'EOF'
#include <mutex>
#include <thread>

static std::mutex mtx;
static thread_local int count;

int main()
{
    std::thread t([] {
        std::lock_guard<std::mutex> lock(mtx);
        ++count;
    });
    t.join();
    return count;
}
EOF
  for crt in nix20 newlib; do
    "${prefix}/bin/m68k-amigaos-g++" -O2 -mcrt="$crt" \
      "${tmpdir}/threads.cc" -o "${tmpdir}/threads-${crt}" \
      || die "std::thread does not link with -mcrt=${crt}"
    printf '  threads %-7s ok\n' "$crt"
  done
)

verify_prefix() {
  local prefix="$1"

  log "Verifying ${prefix}"
  if [[ -x "${prefix}/bin/m68k-amigaos-gcc" ]]; then
    "${prefix}/bin/m68k-amigaos-gcc" --version | head -n 1
  else
    die "missing compiler: ${prefix}/bin/m68k-amigaos-gcc"
  fi

  [[ -f "${prefix}/m68k-amigaos/vbcc/lib/startup.o" ]] || die "missing VBCC target files in ${prefix}"
  verify_vbcc "$prefix"
  [[ -x "${prefix}/bin/vasmppc_std" ]] || die "missing vasmppc_std in ${prefix}"
  [[ -f "${prefix}/m68k-amigaos/include/png.h" ]] || die "missing png.h in ${prefix}"
  [[ -x "${prefix}/bin/gencrc" ]] || die "missing gencrc in ${prefix}"
  if [[ "$THREADS" == amigaos ]]; then
    verify_threads "$prefix"
  fi
  if [[ "$INSTALL_AMITOOLS" -eq 1 ]]; then
    [[ -x "${prefix}/bin/vamos" ]] || die "missing Vamos in ${prefix}"
    "${prefix}/bin/vamos" --help >/dev/null
  fi
}

link_default_prefix() {
  if [[ -z "$DEFAULT_SYMLINK_VERSION" ]]; then
    return
  fi

  local target link="/opt/amiga"
  if [[ "$TARGET" == "ppc-amigaos" ]]; then
    link="/opt/amiga-ppc"
  fi
  if [[ -n "$PREFIX_OVERRIDE" ]]; then
    target="$PREFIX_OVERRIDE"
  else
    target="$(prefix_for_version "$DEFAULT_SYMLINK_VERSION")"
  fi
  [[ -d "$target" ]] || die "cannot link ${link}; target does not exist: ${target}"

  case "$target" in
    /opt/*) ;;
    *) die "--link-default target must be under /opt: ${target}" ;;
  esac

  log "Linking ${link} -> ${target}"
  if [[ "$(id -u)" -eq 0 ]]; then
    ln -sfn "$target" "$link"
  elif command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
    sudo ln -sfn "$target" "$link"
  else
    die "cannot update ${link} without root or passwordless sudo"
  fi
}

main() {
  parse_args "$@"
  detect_jobs

  log "Using ${JOBS} parallel jobs"
  if [[ "$BUILD_HOST" == "mac" ]]; then
    ensure_brew
    configure_macos_tools
  else
    ensure_apt
    configure_linux_tools
  fi

  local spec
  if [[ "$TARGET" == "ppc-amigaos" ]]; then
    for spec in "${VERSION_SPECS[@]}"; do
      build_ppc_version "$spec"
    done
  elif [[ -n "$HOSTED_ON" ]]; then
    build_hosted_version "${VERSION_SPECS[0]}"
  else
    prepare_gencrc
    for spec in "${VERSION_SPECS[@]}"; do
      build_gcc_version "$spec"
    done
  fi

  link_default_prefix
  log "Done"
}

# shellcheck source=ppc-amigaos.sh
. "${SCRIPT_DIR}/ppc-amigaos.sh"

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
