# rmp-image

The images of [`rmp`](https://github.com/omardev29/rmp). One is for making a
game, and the others are CI's, frozen. Each is built by a workflow of its own
that never rebuilds the others:

| Image | Built from | What runs in it |
|---|---|---|
| `ghcr.io/omardev29/rmp-image-minimal` | `minimal/`, `minimal-image.yaml` | **You, making a game**: what it takes to write, build and play one on Linux, LazyVim included, in under 1 GB. amd64 + arm64. [Below.](#the-image-to-make-a-game-in-rmp-image-minimal) |
| `ghcr.io/omardev29/rmp-image-build` | `Dockerfile` (+ `python/`, `ikos/`, `smoke/`, `verify/`), `docker-image.yaml` | Every Linux, Web and Android job: the whole toolchain. amd64 + arm64. |
| `ghcr.io/omardev29/rmp-image-run-alpine` | `alpine/`, `alpine-image.yaml` | The `musl-x64-run` job: Alpine, where the musl binary is started. amd64 only. [Below.](#the-alpine-run-image-rmp-image-run-alpine) |
| `ghcr.io/omardev29/rmp-image-build-riscv64` | `riscv64/`, `riscv64-image.yaml` | The `riscv64` job on a RISE RISC-V runner: native gcc 13, CMake, Ninja, Xvfb and Mesa. riscv64 only, built on RISC-V. [Below.](#the-riscv64-build-image-rmp-image-build-riscv64) |

The template's Linux jobs run **inside the build image** (`container:`), so every
compiler and library is pinned and nothing is downloaded at job time — that's
what makes builds stable and reproducible.

## What "frozen" means here

Four separate things, all of which have to hold or the word is marketing:

| Layer | How it's pinned |
|---|---|
| Base image | `ubuntu:24.04@sha256:…` — by **digest**, not by tag |
| apt packages | Every source points at `snapshot.ubuntu.com/ubuntu/<TIMESTAMP>`, so `apt-get install` resolves to the same bytes forever |
| tcc, IKOS and Apron (built here) | Fetched by **commit SHA**, which is what git checks their bytes against |
| Downloads (CMake, Ninja, zig, UPX, butler, actionlint, Mull, ESBMC, Android cmdline-tools) | Hard-coded `sha256sum -c` on every artifact |
| Python test tools | `python/requirements-ci.txt`: every package pinned with `==` and every wheel by sha256, installed with `--require-hashes --only-binary=:all:` |
| Emscripten | emsdk fetched by **commit SHA**, not by tag (tags are movable) |
| Gradle home | Warmed from the framework at a pinned **commit SHA**, and proven `--offline` before the image is published |

Every version is an `ARG` of the `Dockerfile`, declared right above the step
that uses it: a RUN gets every ARG declared before it in its environment, so a
bump rebuilds its own step and the ones after it, and the steps above come from
the cache. Bump a version deliberately, never by accident — and when you do,
bump the matching row in the template's `thirdparty/FROZEN_VERSIONS.md`; the
template's `tools/versions_check.sh` fails CI if the two drift apart.

The image also writes `/etc/rmp-image-build.json`, a manifest of every pinned
version plus the architecture. Every containerised CI job `cat`s it as its first
step, so a failing log always states exactly which toolchain produced it.

**What "frozen" does not mean here.** Rebuilding this `Dockerfile` unchanged
gives you the same *contents* — same packages, same tarballs, same compilers —
but not necessarily the same image digest. Docker records creation timestamps in
the image config, so two builds minutes apart differ at the metadata level even
when every byte of every layer matches. Bit-identical rebuilds would need
`SOURCE_DATE_EPOCH` plus buildx's `rewrite-timestamp`, which is deliberately not
enabled: the property that matters for CI is that the toolchain cannot change
underneath you, and that is what the pins above buy. Consumers pin the digest
anyway, so they are unaffected either way.

## Contents

Multiarch (`linux/amd64` + `linux/arm64`). Includes:

- C/C++ compilers (gcc, g++, clang), pinned **CMake** and **Ninja**, ccache
- raylib desktop deps (X11 / Wayland / Mesa) + `xvfb` for headless render tests
- Cross toolchains: `aarch64-linux-gnu`, `riscv64-linux-gnu` (+ riscv64 X11 via
  multiarch) and `qemu-user-static` to run foreign binaries
- The Windows build made on Linux: **MinGW-w64** (GCC, both thread models,
  `windres`), **clang-cl** and **lld-link** (LLVM 18's), **xwin** (pinned by
  sha256), which downloads Microsoft's C runtime and Windows SDK for clang-cl
  on the developer's machine, after they accept Microsoft's licence, and
  **Wine** (amd64 only) to start the `.exe` it made. Microsoft's files are never
  in the image: their licence does not allow redistributing them.
- **tcc** 0.9.28rc, built from one commit of tcc's repository, for the
  framework's fast Debug builds of C on x86-64 Linux
- **clangd** (LLVM 18's), for the editor of the `.devcontainer` that the
  framework and every game made from it run in: this image
- **Emscripten** (Web), pinned
- **Android** SDK/NDK + JDK 17 (amd64 only — the NDK host is x86_64)
- Python 3.12 with `tomllib` (stdlib), **Pillow** and **PyYAML** — the three
  things `tools/configure.py`, the Android icon generation and
  `tools/workflow_check.sh` fail without
- The test toolchain:
  - the rest of **LLVM 18** at the system clang's own version (18.1.3):
    `llvm-cov`, `llvm-profdata`, `llvm-cxxfilt`, `llvm-symbolizer`, and
    **compiler-rt** (`libclang-rt-18-dev`), without which that clang compiles
    `-fsanitize=address`, `-fsanitize=fuzzer` and `-fprofile-instr-generate`
    and then cannot link them
  - **cppcheck** (2.13.0, the snapshot's)
  - **valgrind** (3.22.0, the snapshot's) and **libc6-dbg**, whose symbols
    valgrind needs to start at all: the framework's `[dev] sanitize =
    ["valgrind"]` and its nightly run under memcheck
  - **file** (the snapshot's), without which Coverity's `cov-build` does not start
  - **Mull** 0.34.1 for LLVM 18.1.3 — `mull-runner-18` and the clang plugin
    `/usr/lib/mull-ir-frontend-18`; the build refuses a Mull made for another
    LLVM
  - **ESBMC** 8.9, the project's static release: the bounded model checker of the
    framework's `rmp test prove`. Its licences are in `/usr/share/doc/esbmc`
  - **SonarScanner CLI** 8.5.0.16571, with a Java 21 of its own, which sends the
    framework's code to SonarQube Cloud. It is free software (LGPL-3.0, in
    `/usr/share/doc/sonar-scanner`); SonarSource's analyzer of C++ is not, and is not
    here: the scanner downloads it from the server in the run that uses it
  - **IKOS** 3.5 (amd64 only), NASA's analyser by abstract interpretation, for the
    framework's `rmp test ikos`: a reader proved for a file of any size, where ESBMC
    stops at a few bytes. Built here, in a stage of its own, with **Apron** 0.9.15,
    because Ubuntu's package has no polyhedra, the one thing it is wanted for; and
    with **clang 14** beside LLVM 18, the only bitcode it reads. It is under the NASA
    Open Source Agreement 1.3 and Apron under the LGPL 2.1: both licences, both
    sources and the one change to IKOS (`ikos/without-ppl.patch`, which leaves out
    the GPL half of Apron, that IKOS cannot be combined with) are in
    `/opt/ikos/share/doc`
  - gcc 13's **32-bit** libgcc, libstdc++ and libc (amd64 only), for the
    framework's tests as a 32-bit program (`rmp test bits32`), what the web and
    armv7 Android are; `g++-13-multilib`, because `g++-multilib` conflicts with
    the cross compilers
  - **Hypothesis**, **mutmut** and **pytest**, from a hashed lock (below)
- A **Gradle home** at `/opt/gradle-home` (`GRADLE_USER_HOME`) that builds the
  Android project `--offline` (amd64 only; below)
- `actionlint` **and `shellcheck`** — the second is not optional. actionlint has
  no shell analysis of its own: everything it says about a `run:` block comes
  from shelling out to `shellcheck`, and with the binary absent it disables the
  rule and exits 0 on the same file. Verified both ways against a fixture
  workflow (SC2086 reported with it, `Found total 0 errors` without it). The
  hosted runners ship shellcheck, so this only went quiet when the lint job
  moved into the image.
- A smoke check that **invokes** every tool a CI job invokes — not just the
  compilers but `xvfb-run`, `upx`, `objdump`, `zip`, `pkg-config` (including
  the DRM/GBM/EGL modules), `clang-format`, `clang-tidy`, `actionlint` and
  `butler`. A tool that is installed but never run is a tool you find out about
  twenty minutes into a matrix, on a change that had nothing to do with it.
  The test toolchain is held to more than running: from `smoke/`, a profiled
  binary is built, run, merged and reported; cppcheck must refuse an
  out-of-bounds write and accept clean C++20; a sanitized binary must run clean
  **and** be stopped by ASan, UBSan and LSan on the mistake each exists for;
  libFuzzer must finish 100 runs; Mull must report the one mutant `smoke/mull.c`
  leaves alive; ESBMC must prove `smoke/prove.cpp` for every index and refuse it
  with its check a step too far; IKOS must find `smoke/ikos.cpp` safe, having asked
  something of it, and the same reader with a check that forgets where it is, not; a 32-bit program must run under ASan and be
  stopped by it; and mutmut must report killed the one mutant only a Hypothesis
  property can kill.

### Architecture differences

`arm64` has **no Android SDK and no riscv64 multiarch** — both are gated on
`TARGETARCH=amd64` because the NDK host binaries are x86_64-only. The manifest
records the architecture so this is never a surprise at 2 a.m.

It follows that `arm64` has **no warmed Gradle home** either:
`/opt/gradle-home` exists there, empty and writable, so `GRADLE_USER_HOME`
never points at nothing, and the manifest has no `gradle`, `agp`,
`play_services_ads` or `gradle_warm_commit` keys (absent, not faked).
actionlint, butler and the 32-bit libraries are amd64-only too.

The test toolchain is installed on **both**, and the smoke check runs all of it
on both -- the sanitizers stopping their own mistakes, libFuzzer, Mull, pytest
with Hypothesis and mutmut -- because each architecture is built on a runner of
its own architecture, with nothing emulated. (Until 2026-10 arm64 was built
under QEMU, where ASan's shadow memory does not map, and those binaries were
only linked there.)

## Why there is a Gradle home in the image

Every Android job used to download Gradle and every Maven dependency, about six
and a half minutes of it per run. The framework's `_android.yml` cached
`~/.gradle`, but inside a container job that is `/github/home` while Java's
`user.home` is `/root`, so the cache never held anything and was never saved.
A download at job time is exactly what this image exists to remove.

So `GRADLE_USER_HOME=/opt/gradle-home`, the same path for every user (the job's
root, and the framework's `dev_shell.sh`, which runs as `--user $(id -u)` —
hence world-writable), warmed at image build time:

1. The framework is fetched at `GRADLE_WARM_COMMIT` and built the way
   `_android.yml` builds it — `configure.py --require-icons`, a throwaway
   keystore, `assembleDebug` and `bundleRelease` as separate `--no-daemon`
   builds — with AdMob **on**, and again with it **off** (without
   play-services-ads, dependency resolution can settle on other androidx
   versions).
2. The wrapper's zip (138 MB) and the daemon logs are deleted; the unpacked
   distribution is what runs.
3. Both variants are built **again with `--offline`** from a clean tree. If
   anything is missing, the image build fails there, not the first Android job
   after the bump.
4. `init.d/rmp-keep-cache.gradle` disables Gradle's cache cleanup. Without it,
   a `--no-daemon` build deletes whatever it has not touched for 30 days, so a
   month after publishing an `assembleDebug` deletes the release-only
   artifacts and the `bundleRelease --offline` after it fails. Seen with the
   clock faked 60 days ahead: with the default cleanup, `bundleRelease
   --offline` died on lint's jars ("No cached version available for offline
   mode"); with this file, both builds pass.
5. `rmp-warm.properties` records `gradle`, `agp`, `play_services_ads` and
   `warm_commit` (read from the clone with the regexes the framework's
   `versions_check.sh` uses), and the manifest copies them.

A game that adds a Gradle dependency of its own is not in this home and fails
`--offline` loudly. Bump `GRADLE_WARM_COMMIT` whenever raymob's Gradle, AGP or
dependencies change.

## The Python lock

`python/requirements-ci.in` holds the top-level pins; `python/requirements-ci.txt`
is generated from it by `python/lock.py` and is what the Dockerfile installs.
The lock pins the whole graph with `==` and carries the sha256 of every wheel
pip may pick for CPython 3.12 on manylinux x86_64 **and** aarch64 — downloaded
and hashed by `lock.py` and checked against PyPI's published digest, not copied
from an index. PyYAML and Pygments are pinned to the versions **apt** installs:
both are Debian packages in this image (Pygments arrives as a Depends of
cppcheck), and pip cannot uninstall a Debian package, so any other version
fails the build with `Cannot uninstall Pygments 2.17.2, RECORD file not found`.
That pin is why textual (mutmut's UI) resolves to 4.0.0: newer textual needs a
newer Pygments.

To regenerate it, inside this image, from the repository root (the command is
also in `lock.py`'s docstring):

```sh
docker run --rm -v "$PWD":/w -w /w ghcr.io/omardev29/rmp-image-build:latest sh -c '
    apt-get update -qq && apt-get install -y -qq python3-venv >/dev/null &&
    python3 -m venv /tmp/v && /tmp/v/bin/pip install -q pip-tools==7.6.2 &&
    /tmp/v/bin/python python/lock.py'
```

## Publish

`.github/workflows/docker-image.yaml`:

- **Each architecture builds on a runner of its own architecture**:
  `ubuntu-24.04` for amd64, `ubuntu-24.04-arm` for arm64 (free for a public
  repository). Nothing is emulated, and each job runs `verify/image.sh` inside
  the image it built, natively, checking the image's own `arch` against the
  one it was built for. arm64 used to build under QEMU on the amd64 runner, and
  a build with nothing cached took an hour.
- **Pull requests** build and verify both architectures **without pushing**,
  so a broken `Dockerfile` is caught before it reaches `main`.
- **Manual runs** (`gh workflow run docker-image.yaml --ref <branch>`) publish
  only on `main`. On any other branch they build and verify both
  architectures like a pull request and push nothing — not `:latest`, which
  the framework's canary runs on, and not a build cache.
- **Push to `main`** (when `Dockerfile`, `python/`, `ikos/`, `smoke/`, `verify/` or the
  workflow change): each build job pushes its image **by digest**, untagged,
  and verifies that exact digest by running it. A `publish` job then makes the
  multi-architecture list of the two, tagged with the commit SHA; checks that
  the list holds exactly the two verified digests, each on its platform; only
  then moves `latest` to it; and prints the list's **immutable digest** to the
  run summary. Verifying only amd64 once left the arm64 image (what the `arm64`
  and `drm-arm64` jobs run inside) published without ever having been executed.

## Setup

1. Create this repository on GitHub (e.g. `rmp-image`).
2. `git init`, add these files, commit and push.
3. The workflow publishes the image (needs the default `GITHUB_TOKEN`; the repo
   must allow Packages writes — on by default for public repos).
4. Copy the digest from the run summary and pin it in the framework, in the
   **three** places that carry it — `tools/versions_check.sh` fails if any two
   of them disagree:

   | File | What holds it |
   |---|---|
   | `.github/workflows/ci.yml` | `PINNED_IMAGE:` in the `config` job |
   | `.github/workflows/web-backends.yml` | the job's `container: image:` |
   | `thirdparty/FROZEN_VERSIONS.md` | the `build_image_digest` row of its `versions` block |

   **Pin the digest, not `:latest`.** A tag can be moved out from under you; a
   digest cannot.

## The image to make a game in (`rmp-image-minimal`)

`rmp-image-build` has every toolchain of every target and is about 11 GB. This one
has what a game needs on Linux and nothing else: about 800 MB on disk, and some
310 MB to download.

| | |
|---|---|
| Base | Alpine 3.25.1, by digest |
| Compiler | clang 23, with clangd, clang-format and clang-tidy; linked with mold |
| Build | CMake, samurai (Ninja), Python 3, git |
| Window | the X11 and Wayland libraries, and Mesa, which draws on AMD's and Intel's cards and, with none, on the processor |
| Sound | PulseAudio's client, which PipeWire answers too |
| Editor | LazyVim on Neovim 0.12, with its plugins and parsers already in it |

From the game's folder, with the desktop's sockets handed to the container so that
the window opens on your screen:

```sh
podman run --rm -it --init -v "$PWD":/work:Z \
    -e DISPLAY -v /tmp/.X11-unix:/tmp/.X11-unix \
    --device /dev/dri --security-opt label=disable \
    ghcr.io/omardev29/rmp-image-minimal

./rmp run
nvim src/main.cpp
```

The second line is X11, which a Wayland desktop answers too, through XWayland. For Wayland
itself, which a game speaks when its `rmp.toml` says so (`[linux] protocol`), it is:

```sh
    -e WAYLAND_DISPLAY -e XDG_RUNTIME_DIR=/tmp -v "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY:/tmp/$WAYLAND_DISPLAY" \
```

And one more line for sound:

```sh
    -e PULSE_SERVER=unix:/tmp/pulse -v "$XDG_RUNTIME_DIR/pulse/native:/tmp/pulse" \
```

With Docker, add `--user "$(id -u):$(id -g)"`, so that what the build writes is yours.

- **clangd is Alpine's.** Mason's is built for glibc and does not start on musl, so
  LazyVim is told to use the one apk installs (`nvim/lua/plugins/clangd.lua`), and
  Mason downloads nothing on its own. Build once, and clangd knows the whole game.
- **The icons need a [Nerd Font](https://www.nerdfonts.com/) in your terminal**, which is
  outside the container.
- **NVIDIA's own driver is built for glibc** too, so with it the game draws on the
  processor.
- **What is not here** is an `apk add` away: `compiler-rt` for `[dev] sanitize`,
  `lazygit`, `ccache`, `upx`. The web, Windows and Android are `rmp-image-build`'s.

**How it stays small.** Mesa in Alpine 3.25 draws with LLVM 23, so clang is 23 as well
and there is one LLVM for both: with clang 22 it would be 180 MB more. And three
packages have a few files that are needed and a lot that is not, so `packages.sh`
takes only those files: Mesa's headers without its OpenCL, `llvm-ar` and five more
without all of LLVM's tools, and `tree-sitter` without Node.

**What is pinned.** The base by digest, and LazyVim and every plugin by commit, in
`nvim/lazy-lock.json`. Alpine's packages are the newest of the 3.25 branch when the
image is built. To update the plugins, run `:Lazy update` inside the image and copy
`/home/dev/.config/nvim/lazy-lock.json` over that file.

**Verified by use.** `minimal/verify/image.sh` runs on each architecture before
anything is published, with no network and as a user that is not root. It makes a
game with the framework, builds it for debug and for release, opens it on an X server
and on a Wayland compositor through their sockets, and opens its code in LazyVim,
where clangd has to be Alpine's, see a mistake planted there and find the definition of
one of the framework's functions. To build it and check it here:

```sh
docker build -t rmp-image-minimal minimal/
bash minimal/verify/image.sh rmp-image-minimal ../rmp
```

## The Alpine run image (`rmp-image-run-alpine`)

`alpine/Dockerfile`. The framework ships `linux-x64-musl` for Alpine and every
other musl distribution, and its `musl-x64-run` job starts that binary **on
Alpine**, twice: the headless build, which renders the golden frame with
raylib's software renderer, and the archive a player downloads -- a desktop
program, packed by UPX, started under `xvfb-run` on Mesa's llvmpipe. That job
used to pull `alpine@sha256:…` from Docker Hub and `apk add` the desktop half at
job time. A Linux job downloads nothing, so this image is that Alpine with that
desktop already in it, and the framework pins it by digest.

- **Base**: `alpine:3.20.10@sha256:c64c687c…`, the digest the job used to pull.
- **Packages**: exactly what the job installed -- `xvfb-run mesa-gl
  mesa-dri-gallium libxcursor libxrandr libxi libxinerama` -- and nothing
  else. No compiler, no shell beyond busybox, no Python.
- **amd64 only.** `musl-x64-run` is x64 and is the one job that runs it; the
  Dockerfile refuses to build for any other architecture, and the workflow
  builds only `linux/amd64`.
- **No init inside.** The job starts the game with `docker run --init`, because
  `xvfb-run` as a container's PID 1 hangs. That init is the engine's own
  (`docker-init`, which is tini; podman's is catatonit), so nothing is
  downloaded for it and the image does not carry a second one.
- **Not the job's container.** The runner injects a glibc-linked Node into a
  container job, and in a musl-only image it does not start; the job runs on the
  plain runner and enters this image with `docker run`, with `--network none`.

**What is pinned, and what is not.** The base is pinned by digest. The packages
are not pinned to versions, and cannot usefully be: Alpine keeps one version of
each package per release branch and deletes the one it replaces, so
`apk add foo=1.2-r0` breaks the day a security fix lands, and there is no
snapshot archive like `snapshot.ubuntu.com` to point at. What CI runs is frozen
by the digest the framework pins. What a rebuild installs floats within v3.20,
and `/etc/rmp-image-run-alpine.json` lists **every** installed package with its
version, read from apk's own database, so two builds can be diffed line by line.
The job prints it first, like the build image's manifest.

**Proved, not just installed.** `alpine/smoke/glx.c` is built in a throwaway
stage against the same Alpine and copied in as `rmp-glx-smoke`. It `dlopen()`s
every library GLFW's X11 backend opens, by the soname GLFW asks for, makes a
GLX context on the display `xvfb-run` started, requires the renderer to be
`llvmpipe` (not softpipe, which is what Mesa falls back to when LLVM cannot be
loaded), draws a triangle and reads two pixels back. The image build runs it,
and `alpine/verify/image.sh` runs it again on the built image -- with
`--init` and `--network none`, the way the framework runs it -- before
anything is published. Mesa 24 tries zink first and logs `ZINK: failed to load
libvulkan.so.1` and `glx: failed to create drisw screen` before it settles on
llvmpipe; those lines are expected.

**Publish** (`.github/workflows/alpine-image.yaml`, on `alpine/**` and itself
only): one job on `ubuntu-24.04`. Pull requests and manual runs off `main`
build and verify and push nothing. On `main` the image is pushed **by digest**,
pulled back and verified at that digest, and only then tagged `:<commit>` and
`:latest` (`--prefer-index=false`, so the tags name the verified digest and
not a new one-entry index). The digest goes to the run summary.

Pin it in the framework in the **two** places that carry it --
`tools/versions_check.sh` fails if they disagree:

| File | What holds it |
|---|---|
| `.github/workflows/_linux.yml` | `RUN_IMAGE:` in the `musl-x64-run` job's `env:` |
| `thirdparty/FROZEN_VERSIONS.md` | the `run_alpine_digest` row of its `versions` block |

The framework's job pulls it with its own `GITHUB_TOKEN`, which can read a
package of another repository only when that package is public -- and a game
made with `rmp new` pulls it from yet another repository. So **the package must
be public**, like `rmp-image-build`: after the first publish, check its visibility
in the package's settings.

To build and check it locally:

```sh
docker build -t rmp-image-run-alpine alpine/
docker run --rm --init --network none -e EXPECT_ARCH=amd64 \
    -v "$PWD/alpine/verify:/verify:ro" rmp-image-run-alpine sh /verify/image.sh
```

## The riscv64 build image (`rmp-image-build-riscv64`)

`riscv64/Dockerfile`. The framework builds `linux-riscv64-glibc` natively on a
RISC-V board -- [RISE](https://riscv-runners.riseproject.dev/)'s (`runs-on: ubuntu-24.04-riscv`)
or [Cloud-V](https://cloud-v.co/github-riscv-runner)'s (`[self-hosted, milkv-pioneer]`), as its
`[ci] riscv64` says -- and falls back to cross-compiling in the build image, under QEMU, when the
board fails or none comes. The native job enters this image with `docker run` to build, pack and
start the game, so it downloads nothing at job time.

The build image cannot serve: it is amd64 and arm64, and most of it (zig's cache, Mull, emsdk,
the Android SDK, mingw, wine, xwin, Kitware's CMake and UPX's release binaries) has no riscv64
build. This image is only what the riscv64 job needs:

- Ubuntu 24.04 riscv64, from the same `ubuntu:24.04` index digest and the same apt snapshot as
  the build image, so its gcc 13 and glibc are the ones the cross toolchain uses. The native and
  the cross build of a commit are the same binary: one size line, one glibc floor.
- CMake 3.30.3, compiled here from its release source (sha256-pinned), because Kitware publishes
  no riscv64 binary. Ninja is noble's 1.11.1.
- No UPX: the framework never packs `linux-riscv64-glibc`. UPX 5.2.0's riscv64 stub dies with
  SIGTRAP on every kernel before 6.3 (RISE's boards run 5.10): `memfd_create(MFD_EXEC)` is EINVAL
  there, and that stub, unlike the amd64 and arm64 ones, never retries without the flag.
- The X11/GL headers, Xvfb, xauth and Mesa's llvmpipe, proven at build time by drawing a triangle
  (`riscv64/smoke/glx.c`, the Alpine image's own smoke program).

`riscv64-image.yaml` builds it on a RISE runner (riscv64 only: the Dockerfile refuses any other
architecture), runs `riscv64/verify/image.sh` in it with no network, and on main pushes it,
pulls it back by digest, verifies that digest and only then tags it. Pin the digest from the
run summary in the framework: `riscv64_build_image` in `ci.yml` and `build_riscv64_digest` in
`thirdparty/FROZEN_VERSIONS.md`.

## Notes

- **rrespacker is NOT in the image.** It is paid/closed. The template uses the
  open `tools/rres_pack` instead (built by CMake, used by `pack_resources`).
- The image is large (Android + emsdk + cross toolchains). Layer caching goes to
  a **registry** cache (`:buildcache`), not the Actions cache — at ~10 GB the
  image blows straight through the 10 GB per-repo Actions cache limit and would
  evict itself on every run.
- Actions in the workflow are pinned by full SHA and use Node 22+ (Node 20
  actions are being deprecated by GitHub). Dependabot watches the actions; the
  base image digest is bumped by hand (`.github/dependabot.yml` says why).
