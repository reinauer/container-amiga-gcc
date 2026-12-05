# amiga-gcc toolchains for Linux and macOS

Build scripts, container images and prebuilt archives for the
[AmigaPorts m68k-amigaos-gcc](https://github.com/AmigaPorts/m68k-amigaos-gcc)
cross toolchain (the continuation of
[Stefan "Bebbo" Franke](https://github.com/bebbo)'s amiga-gcc), and for the
AmigaPorts `ppc-amigaos` (AmigaOS 4) cross toolchain.

One script, `build.sh`, builds the toolchain on Linux and macOS. The container
image and the release archives are both produced with it, so all three ways of
getting the toolchain give you the same installation.

Supported GCC versions:

| Version  | amiga-gcc branch |
|----------|------------------|
| `16.2`   | `amiga16.2`      |

GCC 6.5.0b (`amiga6`) and GCC 13.4 (`amiga13.4`) are no longer built or
published. The existing `gcc-v6.5.0b` and `gcc-v13.4` images stay available;
`gcc-v13.4` is the last 13.4 build, `gcc-v13.4-20261128`.

`ppc-amigaos` GCC 16.2 is built from the same
[AmigaPorts gcc](https://github.com/AmigaPorts/gcc) branch, `amiga16.2`, and
binutils 2.46 from the
[AmigaPorts binutils-gdb](https://github.com/AmigaPorts/binutils-gdb) branch
`amiga-2.46`.

## What is included

Each `m68k-amigaos` installation is a self-contained prefix with:

- GCC (C and C++) and binutils for `m68k-amigaos`, with HUNK LTO support
- GDB, vasm (for 68k, and `vasmppc_std` for PowerPC), vlink and vbcc
- libnix, ixemul, clib2, libpthread, libdebug and the AmigaOS NDK (3.2 by
  default)
- zlib, libpng and FreeType built for every multilib
- amitools ([reinauer/amitools](https://github.com/reinauer/amitools),
  `Drop_AccessStruct`), including the Vamos
  AmigaOS emulator, `xdftool`, `romtool` and `hunktool`
- FlexCat, fd2sfd, fd2pragma, sfdc, ira and gencrc

Each `ppc-amigaos` installation has:

- GCC (C and C++) and binutils for `ppc-amigaos`
- the AmigaOS 4 SDK (54.16 by default), downloaded from Hyperion, with its
  newlib runtime
- clib2 from AmigaPorts and clib4 (from AmigaPorts' fork), built with the
  new compiler, also for SPE (the A1222)
- vbcc for `ppc-amigaos` (`vc`), with `vasmppc_std` and vlink
- lha

## Getting the toolchain

### Container image

Images are published on [Docker Hub](https://hub.docker.com/r/stefanreinauer/amiga-gcc/),
with the same tags mirrored to the GitHub Container Registry
(`ghcr.io/reinauer/container-amiga-gcc`). Docker Hub is the canonical
location.

| Tag                      | Contents                       |
|--------------------------|--------------------------------|
| `gcc-v13.4`              | GCC 13.4, no longer updated    |
| `gcc-v16.2`, `latest`    | GCC 16.2                       |
| `gcc-v16.2-ppc`          | GCC 16.2 for `ppc-amigaos`     |
| `gcc-vVERSION-YYYYMMDD`  | A specific dated build         |
| `16.2-rcN`, `16.2`       | GCC 16.2 from that release of [AmigaPorts/m68k-amigaos-gcc](https://github.com/AmigaPorts/m68k-amigaos-gcc/tags) |

The toolchain is installed in `/opt/amiga` (`/opt/amiga-ppc` for
`ppc-amigaos`) and is on `PATH`:

```sh
podman run --rm -v "$PWD:/src" -w /src stefanreinauer/amiga-gcc:gcc-v16.2 \
  m68k-amigaos-gcc hello.c -o hello -noixemul
podman run --rm -v "$PWD:/src" -w /src stefanreinauer/amiga-gcc:gcc-v16.2-ppc \
  ppc-amigaos-gcc hello.c -o hello
```

`docker` works the same way.

### Prebuilt archives

The **Build native toolchain archives** workflow builds `.tar.xz` archives
for Linux x86_64 and macOS ARM64 for every supported version. Releases are
published on the [Releases page](https://github.com/reinauer/container-amiga-gcc/releases);
builds from every push to `main` are also kept as artifacts of their workflow
run.

A release is cut by running the workflow by hand; it tags the commit it ran
from with the build date, such as `v2026-10-28`, and another run on the same
day replaces that release. Given a release tag of
[AmigaPorts/m68k-amigaos-gcc](https://github.com/AmigaPorts/m68k-amigaos-gcc/tags),
GCC 16.2 is built from that release instead of the branches, for
m68k-amigaos and ppc-amigaos alike, and the release notes say so. A release
also rebuilds the container images the same way and with the same build
date, so that the images and the archives of a release hold the same
compilers (see [Publishing images](#publishing-images)). A new upstream
release needs no change here, just another run:

```sh
gh workflow run toolchain-archives.yml -f release_tag=v16.2-rc22
```

An archive contains a dated installation and a stable symlink to it:

```
opt/amiga-16.2-20260825/
opt/amiga-16.2 -> amiga-16.2-20260825
```

`ppc-amigaos` archives are named `amiga-ppc-gcc-…` and install
`opt/amiga-ppc-16.2-…` and `opt/amiga-ppc-16.2`.

`amiga-gcc-16.2-YYYYMMDD-amigaos-m68k.lha` is GCC 16.2 that runs on AmigaOS
itself, on a 68020 or later with or without an FPU, with binutils, the C libraries and the
NDK. It holds one directory, such as `amiga-16.2-20261201`, to unpack
anywhere on the Amiga. It is built with the Linux m68k-amigaos toolchain of
the same run (`build.sh --host m68k-amigaos`, see below), and from the same
release tag, if there is one.

`install_release.sh` installs the latest release for the host it runs on:
it downloads the Linux or macOS archives, unpacks their dated
installations into `/opt`, points the `/opt/amiga-16.2` and other symlinks
at them and, on macOS, clears the quarantine flag. It runs `sudo` itself
when it needs to. Installations that already exist are not downloaded
again:

```sh
./install_release.sh                    # every toolchain of the latest release
./install_release.sh -o amiga-16.2      # only m68k-amigaos GCC 16.2
./install_release.sh -t v2026-10-29 -n  # what an older release would install
```

To install an archive by hand, extract it at the root of the file system so
that it lands in `/opt`:

```sh
sudo tar -xJf amiga-gcc-16.2-20260825-linux-x86_64.tar.xz -C /
export PATH=/opt/amiga-16.2/bin:$PATH
```

Several versions and dates can be installed side by side.

`zprofile` is an example for zsh: add it to `~/.zprofile` to get `amiga16`,
which puts the installed m68k-amigaos GCC 16.2 toolchain first on `PATH`, as
it is by default, with `ppc-amigaos` always on `PATH`.

On macOS, browser downloads may carry a quarantine flag that triggers an
"Apple could not verify" warning for every executable. If you trust the
downloaded toolchain, remove the flag after extraction:

```sh
sudo /usr/bin/xattr -rd com.apple.quarantine /opt/amiga-*-20261002/
```

Replace `20261002` with the date of your installation. This only clears the
flag on those directories; it does not disable Gatekeeper.

### Building from source

```sh
./build.sh                       # 16.2 into /opt/amiga-vVERSION-YYYYMMDD
./build.sh --version 16.2 --prefix /opt/amiga-16.2
./build.sh --target ppc-amigaos  # 16.2 into /opt/amiga-ppc-v16.2-YYYYMMDD
./build.sh --version 16.2 --release-tag v16.2-rc21  # a release, not the branch
```

`--release-tag` builds a release of AmigaPorts/m68k-amigaos-gcc, v16.2-rc18
or later, with every module at that release's tag instead of its branch.

`--host m68k-amigaos` builds, on Linux, a toolchain that runs on AmigaOS
instead, as AmigaPorts' own AmigaOS package is built, but for any 68020 or
later (`-m68020-60 -msoft-float`) instead of a 68040 with FPU. Its target
libraries are compiled by an installed m68k-amigaos cross toolchain of the
same GCC version, `--bootstrap-prefix` or the one on `PATH`. When that
toolchain has Vamos, the build runs the new tools under it to check them:

```sh
./build.sh --version 16.2 --host m68k-amigaos --bootstrap-prefix /opt/amiga-16.2
```

On Ubuntu the script installs missing packages with `apt-get` (`--skip-apt`
to opt out). On macOS it installs its dependencies with Homebrew
(`--skip-brew` to opt out) and builds with Homebrew GCC.

Run `./build.sh --help` for all options, including the NDK version, install
prefix layout, host compilers and reuse of existing source trees. For
`ppc-amigaos`, `--sdk-archive` uses a local copy of the SDK instead of
downloading it.

### Building container images

`update_docker.sh` builds the images the same way as the published ones: every
supported version from its branch, tagged `gcc-vVERSION` and
`gcc-vVERSION-YYYYMMDD` (`gcc-vVERSION-ppc` and `gcc-vVERSION-ppc-YYYYMMDD`
for `ppc-amigaos`), with `latest` pointing at GCC 16.2. CI runs this
script too. Use `--no-push` to only build and tag them locally:

```sh
./update_docker.sh --no-push            # asks before each step
./update_docker.sh --no-push --no-skip  # runs all steps without asking
```

`--gcc-version VER` builds only the images of that GCC version, both targets;
repeat it for more. `latest` moves only when its version is among them.
`--release-tag TAG` builds the GCC version of a release from that release,
as the toolchain archives do: the m68k-amigaos image as
`build.sh --release-tag` does, also tagged with the release without its "v",
and the ppc-amigaos image with gcc and binutils at the release's
`m68k-amigaos-gcc-TAG` tags. The other versions are still built from their
branches. `--date YYYYMMDD` sets the date of the dated tags:

```sh
./update_docker.sh --no-push --gcc-version 16.2
./update_docker.sh --no-push --release-tag v16.2-rc21  # also amiga-gcc:16.2-rc21
```

Set `DOCKER_CLI=podman` to build with Podman instead of Docker.

To build a single image by hand:

```sh
podman build --build-arg BUILD_GCC_VERSION=16.2 \
  --build-arg BUILD_GCC_BRANCH=amiga16.2 -t amiga-gcc:16.2 .
```

With Docker, name the `Containerfile` explicitly:

```sh
docker build -f Containerfile --build-arg BUILD_GCC_VERSION=16.2 \
  --build-arg BUILD_GCC_BRANCH=amiga16.2 -t amiga-gcc:16.2 .
```

For a release, add `--build-arg BUILD_RELEASE_TAG=v16.2-rc21`, with the
matching `BUILD_GCC_VERSION`. A ppc-amigaos image of a release instead takes
`BUILD_GCC_BRANCH=m68k-amigaos-gcc-v16.2-rc21` and
`BUILD_BINUTILS_REF=m68k-amigaos-gcc-v16.2-rc21`.

For `ppc-amigaos`, add `--build-arg BUILD_TARGET=ppc-amigaos` and pass the
AmigaPorts/gcc ref as `BUILD_GCC_BRANCH`:

```sh
podman build --build-arg BUILD_TARGET=ppc-amigaos \
  --build-arg BUILD_GCC_VERSION=16.2 \
  --build-arg BUILD_GCC_BRANCH=amiga16.2 -t amiga-gcc:16.2-ppc .
```

## Publishing images

Every push to `main` that changes what goes into the images builds them and
publishes them to GHCR; a newer push cancels the build still running for an
older one. A release of the toolchain archives rebuilds them too, with its
build date and, if it has one, its release tag of
AmigaPorts/m68k-amigaos-gcc. Then GCC 16.2 is built from that release and
also tagged with it, such as `16.2-rc21`, while the other versions come from
their branches. The workflow can also be run by hand:

```sh
gh workflow run publish.yml                              # from the branches
gh workflow run publish.yml -f release_tag=v16.2-rc21   # 16.2 from rc21
```

Docker Hub is updated from GHCR, without rebuilding:

```sh
docker login docker.io
./copy_to_dockerhub.sh
```

`copy_to_dockerhub.sh` finds the newest dated build on GHCR, lists its tags
(`gcc-vVERSION`, `gcc-vVERSION-YYYYMMDD` and `latest`) and the release
images (such as `16.2-rc21`), and asks before copying them. It also points
`latest` of the retired `stefanreinauer/amigappc-gcc` repository at the
newest `gcc-vVERSION-ppc` image, for users of the old ppc-amigaos images.
Tags that are already up to date are skipped. Use `--dry-run` to only list
them and `--yes` to copy without asking.

Without `--no-push`, `update_docker.sh` builds the images locally (all
versions, or those that `--gcc-version` selects) and pushes
them to Docker Hub directly, asking before each step.

Docker Hub only ever gets `linux/amd64` images. The images are built for one
architecture, the build host's, so an arm64 build pushed from an Apple
Silicon Mac would replace the amd64 images most users pull. Both scripts
refuse that: `update_docker.sh` won't build for Docker Hub on a host that
isn't amd64 and checks every image before pushing it, and
`copy_to_dockerhub.sh` copies nothing if any image it would copy has another
platform.

Both scripts read the registry accounts from `registry.conf`. To publish from
a fork, change the user and repository names there:

```sh
GITHUB_USER="reinauer"              # ghcr.io/GITHUB_USER/GITHUB_REPO
GITHUB_REPO="container-amiga-gcc"
DOCKERHUB_USER="stefanreinauer"     # docker.io/DOCKERHUB_USER/DOCKERHUB_REPO
DOCKERHUB_REPO="amiga-gcc"
```

A fork should also empty `DOCKERHUB_PPC_LEGACY_REPOSITORY`, which names the
retired `amigappc-gcc` repository.

The `--repository`, `--source` and `--destination` options override these
for a single run. The GitHub workflows don't use `registry.conf`; they
publish to the GHCR package of the repository they run in.

## Usage notes

### Running programs with Vamos

Vamos runs AmigaOS command-line programs on the host, which is handy for
tests and CI:

```sh
m68k-amigaos-gcc hello.c -o hello -noixemul
vamos hello
```

### vbcc

vbcc is the one the m68k-amigaos-gcc toolchain builds and installs. `vc`
finds its configs next to itself in `bin`, so no environment setup is needed.
A `VBCC` variable set for another vbcc installation takes precedence: unset
it to use this one.

```sh
vc hello.c -o hello            # default config
vc +aos68k hello.c -o hello    # select a target config
```

The available configs are `aos68k`, `aos68km`, `aos68kr` and `kick13`.
`aos68km` and `aos68kr` link vbcc's minimal startup code, which opens no
libraries: programs built with them open `dos.library` themselves.

### AmigaOS 4 C runtimes

`ppc-amigaos-gcc` links against newlib by default. `-mcrt=clib2` and
`-mcrt=clib4` select the other runtimes. `-athread=native` or `single`
selects the thread model for C++, as does `-athread=pthread` with clib4:

```sh
ppc-amigaos-gcc -O2 hello.c -o hello
ppc-amigaos-g++ -O2 -mcrt=clib4 -athread=native hello.cc -o hello
```

`-mcpu=8548` generates SPE code for the A1222, whose e500v2 has no
classic floating point unit. Use it with `-mcrt=clib2` (or `clib2-ts`)
or `-mcrt=clib4`, which have libraries built for SPE:

```sh
ppc-amigaos-gcc -O2 -mcpu=8548 -mcrt=clib2 prog.c -o prog -lm
ppc-amigaos-gcc -O2 -mcpu=8548 -mcrt=clib4 prog.c -o prog -lm
```

clib4 is a shared library, so an SPE program needs its SPE build of
`clib4.library` at run time: `ppc-amigaos/SDK/clib4/spe/clib4.library`.
It runs classic clib4 programs too, so on the A1222 it replaces the
classic `ppc-amigaos/SDK/clib4/clib4.library` in `LIBS:`.

newlib is a classic build in the SDK. An SPE program linked with it has
to keep floating point values out of its calls into the C library, such
as `printf("%f")` or `sin()`: SPE passes them in other registers. SPE
programs don't run on other AmigaOS 4 machines.

## History

This repository started as a fork of
[Sebastian Bergmann](https://github.com/sebastianbergmann)'s
`container-amiga-gcc`, a Dockerfile that built amiga-gcc in a container.
It has since been rewritten: the build now lives in `build.sh` and runs
natively on Linux and macOS, several GCC versions are built and published
side by side, and native toolchain archives are produced alongside the
container images. Thanks to Sebastian for the original work.
