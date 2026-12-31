# rmp — CI build image
#
# One image with the full toolchain so CI builds are reproducible and download
# nothing at job time. Built for linux/amd64 and linux/arm64.
#
# EVERYTHING IS PINNED, and "pinned" here means:
#   * the base image by @sha256 digest, not by tag;
#   * every apt package by an Ubuntu *snapshot* timestamp, so `apt-get install`
#     resolves to the same bytes today and in two years;
#   * every downloaded tarball/zip/.deb verified against a hard-coded sha256;
#   * every Python package by version AND by the sha256 of its wheel
#     (python/requirements-ci.txt, installed with --require-hashes);
#   * emsdk by commit SHA, not by tag (tags are movable), and the Gradle home
#     warmed from a framework commit SHA.
#
# Bump a version deliberately, never by accident. When you bump anything here,
# bump the matching row in the template's thirdparty/FROZEN_VERSIONS.md —
# tools/versions_check.sh fails CI if the two drift apart.
#
#   docker build -t rmp-image-build .

# ---------------------------------------------------------------------------
# Base image, pinned by digest. This is `ubuntu:24.04` as of 2026-08-10.
# ARG-before-FROM is the only way to parameterise the base image.
# ---------------------------------------------------------------------------
ARG UBUNTU_DIGEST=sha256:561618e2c15bf2397621dd04f96926663a3b5616c189cf7e38db7e82f5c538ea
# Up here too, because more than one stage below asks for them: Ubuntu's archive on
# a day (the block that freezes apt says why), and the IKOS that a stage of its own
# builds and the manifest names.
ARG APT_SNAPSHOT=20260801T000000Z
ARG IKOS_VERSION=3.5
ARG IKOS_COMMIT=1d98c65d282554ffb6997dba67b0f8e41e22e169
ARG APRON_VERSION=0.9.15
ARG APRON_COMMIT=b3172bd51e4bb0135716a300cab424a56970d96f

# The stage every other one starts from: Ubuntu, with its apt frozen.
FROM ubuntu:24.04@${UBUNTU_DIGEST} AS base

# ---------------------------------------------------------------------------
# Pinned versions. Each ARG is declared right above the step that uses it, not
# in one block up here: every RUN after an ARG gets it in its environment, so a
# value that changes is a cache miss for every step below its declaration. At
# the top, bumping any version -- the Gradle warm commit, a tool's patch
# release -- rebuilt the whole image from the first apt-get; next to its step,
# it rebuilds that step and the ones after it. ARG, not ENV: overridable with
# --build-arg, and they do not leak into the runtime environment of every
# downstream CI job. Only the handful of values that tools actually read at
# runtime are re-exported as ENV further down.
#
# A new tool's step, and its ARG, go as low as the steps it needs allow: when a
# step changes, everything under it is built again.
# ---------------------------------------------------------------------------
ARG TARGETARCH

ENV ANDROID_HOME=/opt/android-sdk \
    EMSDK_HOME=/opt/emsdk \
    DEBIAN_FRONTEND=noninteractive

# ---------------------------------------------------------------------------
# Freeze apt to a snapshot timestamp.
#
# Two things worth knowing before you touch this block:
#   1. snapshot.ubuntu.com is HTTPS-only (plain http 301s), so apt needs
#      ca-certificates before it can reach it. The base image may or may not
#      ship them, hence the one-package bootstrap against the default sources.
#      ca-certificates is re-resolved from the snapshot in the main install
#      below, so the version that survives into the image is the pinned one.
#   2. The rewrite is UNCONDITIONAL. It used to be gated on amd64, with arm64
#      left on ports.ubuntu.com — do that here and the arm64 variant ends up
#      with no repositories at all.
# ---------------------------------------------------------------------------
# Ubuntu archive snapshot. https://snapshot.ubuntu.com serves the archive AND
# the ports (arm64/riscv64) content from a single host, so one set of sources
# covers every architecture we build for.
ARG APT_SNAPSHOT
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends ca-certificates; \
    rm -rf /var/lib/apt/lists/*; \
    rm -f /etc/apt/sources.list.d/ubuntu.sources; \
    printf '%s\n' \
        "deb https://snapshot.ubuntu.com/ubuntu/${APT_SNAPSHOT} noble main universe restricted multiverse" \
        "deb https://snapshot.ubuntu.com/ubuntu/${APT_SNAPSHOT} noble-updates main universe restricted multiverse" \
        "deb https://snapshot.ubuntu.com/ubuntu/${APT_SNAPSHOT} noble-security main universe restricted multiverse" \
        > /etc/apt/sources.list; \
    # A frozen snapshot eventually looks "expired" to apt: the noble Release
    # file is dated 2024-04-25 and never moves again.
    printf '%s\n' 'Acquire::Check-Valid-Until "false";' \
        > /etc/apt/apt.conf.d/99no-check-valid-until; \
    apt-get update

# ---------------------------------------------------------------------------
# IKOS, built in a stage of its own (amd64 only)
# ---------------------------------------------------------------------------
# NASA's analyser by abstract interpretation: what the framework's `rmp test prove`
# asks, beside ESBMC, about memory for every size of a file and every number of
# loops. Ubuntu packages it, but without Apron, so without the polyhedra: the domain
# that keeps `at + count <= size` between three numbers that are all unknown, which is
# what every reader of a file is made of. So it is built here, with Apron.
#
# WITHOUT PPL, on purpose: ikos/without-ppl.patch says why (a licence), and the step
# checks that nothing of it is linked.
#
# A stage, because the 1.5 GB it takes to build (LLVM 14's libraries, Boost) are
# nothing the image runs. What is copied out of it is /opt/ikos: the two programs, the
# four libraries of Apron they load, and, as both licences ask, the licences and the
# sources they were built from, the patch with them.
FROM base AS ikos
ARG TARGETARCH
ARG IKOS_VERSION
ARG IKOS_COMMIT
ARG APRON_VERSION
ARG APRON_COMMIT
COPY ikos/ /tmp/ikos-patches/
RUN set -eux; \
    mkdir -p /opt/ikos; \
    if [ "$TARGETARCH" != "amd64" ]; then echo "IKOS: amd64 only; skipping"; exit 0; fi; \
    apt-get install -y --no-install-recommends \
        build-essential cmake git \
        llvm-14-dev clang-14 \
        libboost-dev libboost-filesystem-dev libboost-thread-dev libboost-test-dev \
        libgmp-dev libmpfr-dev libsqlite3-dev libtbb-dev libedit-dev zlib1g-dev libzstd-dev; \
    at() { \
        mkdir -p "$1"; cd "$1"; git init -q; \
        git fetch -q --depth 1 "$2" "$3"; git checkout -q FETCH_HEAD; \
        test "$(git rev-parse HEAD)" = "$3"; \
    }; \
    doc=/opt/ikos/share/doc; mkdir -p "$doc"; \
    at /tmp/apron https://github.com/antoinemine/apron "$APRON_COMMIT"; \
    test "$(sed -nE 's/^VERSION_M[A-Z]+ = //p' version.mk | paste -sd.)" = "$APRON_VERSION"; \
    git archive --prefix="apron-${APRON_VERSION}/" -o "$doc/apron-${APRON_VERSION}.tar.gz" HEAD; \
    cp COPYING "$doc/COPYING.apron"; \
    ./configure -prefix /opt/ikos -no-cxx -no-ppl -no-pplite -no-glpk -no-ocaml -no-java; \
    make -j"$(nproc)"; \
    make install; \
    at /tmp/ikos https://github.com/NASA-SW-VnV/ikos "$IKOS_COMMIT"; \
    git archive --prefix="ikos-${IKOS_VERSION}/" -o "$doc/ikos-${IKOS_VERSION}.tar.gz" HEAD; \
    cp LICENSE.txt "$doc/LICENSE.ikos.txt"; \
    cp /tmp/ikos-patches/without-ppl.patch "$doc/"; \
    patch -p1 < /tmp/ikos-patches/without-ppl.patch; \
    cmake -S . -B /tmp/ikos-build -DCMAKE_BUILD_TYPE=Release \
        -DLLVM_CONFIG_EXECUTABLE=/usr/bin/llvm-config-14 -DAPRON_ROOT=/opt/ikos \
        -DINSTALL_PYTHON_VIRTUALENV=OFF -DPYTHON_VENV_EXECUTABLE=/usr/bin/python3; \
    cmake --build /tmp/ikos-build -j"$(nproc)" --target ikos-pp ikos-analyzer; \
    rm -rf /opt/ikos/bin /opt/ikos/include; \
    mkdir -p /opt/ikos/bin; \
    find /tmp/ikos-build -type f \( -name ikos-pp -o -name ikos-analyzer \) \
        -exec install -m 0755 -s -t /opt/ikos/bin {} +; \
    ldd /opt/ikos/bin/ikos-analyzer; \
    loads=" $(ldd /opt/ikos/bin/ikos-analyzer | sed -nE 's#^.* => /opt/ikos/lib/([^ ]+) .*$#\1#p' | tr '\n' ' ')"; \
    for lib in /opt/ikos/lib/*; do \
        case "$loads" in *" ${lib##*/} "*) ;; *) rm -f "$lib" ;; esac; \
    done; \
    ls /opt/ikos/lib; \
    if ldd /opt/ikos/bin/ikos-analyzer | grep -iE "ppl|pkgrid"; then exit 1; fi; \
    ldd /opt/ikos/bin/ikos-analyzer | grep -q "/opt/ikos/lib/libpolkaMPQ.so"; \
    du -sh /opt/ikos

# ---------------------------------------------------------------------------
# The image
# ---------------------------------------------------------------------------
FROM base
ARG TARGETARCH
ARG APT_SNAPSHOT
ARG IKOS_VERSION
ARG APRON_VERSION

# ---------------------------------------------------------------------------
# Base packages: compilers, raylib desktop deps, cross toolchains, qemu, misc
# ---------------------------------------------------------------------------
RUN apt-get install -y --no-install-recommends \
        build-essential \
        gcc \
        g++ \
        clang \
        # The rest of LLVM 18, for the clang above. Without it that clang
        # compiles -fsanitize=address, -fsanitize=fuzzer and
        # -fprofile-instr-generate and then cannot LINK them ("cannot find
        # .../libclang_rt.profile-x86_64.a"), and there is no llvm-cov or
        # llvm-profdata to read a profile with. All three at the clang's own
        # version, 18.1.3, from the same snapshot:
        #   llvm-18            llvm-cov-18, llvm-profdata-18, llvm-cxxfilt-18,
        #                      llvm-symbolizer-18 (readable sanitizer stacks)
        #   llvm               the unversioned names, so scripts say llvm-cov
        #   libclang-rt-18-dev compiler-rt: the asan, ubsan, lsan, fuzzer and
        #                      profile runtimes
        llvm-18 \
        llvm \
        libclang-rt-18-dev \
        # cppcheck, the second static analyser next to clang-tidy's. Its
        # Depends pull in Debian's python3-pygments, which is why
        # python/requirements-ci.in pins Pygments to that exact version.
        cppcheck \
        # valgrind's memcheck, for the framework's [dev] sanitize =
        # ["valgrind"] and its nightly run: every leak and bad read of an
        # uninstrumented Debug build. libc6-dbg is not optional decoration:
        # valgrind redirects strlen in ld.so by its symbols, and without them
        # it stops at "Fatal error at startup: a function redirection which is
        # mandatory for this platform-tool combination cannot be set up".
        valgrind \
        libc6-dbg \
        # file: Coverity's cov-build asks it what each program it watches is, and
        # does not start without it.
        file \
        git \
        ca-certificates \
        curl \
        wget \
        unzip \
        zip \
        xz-utils \
        ccache \
        pkg-config \
        # shellcheck, and it is NOT optional decoration: actionlint has no
        # shell analysis of its own. Everything it reports about a `run:` block
        # comes from shelling out to this binary, and when it is missing the
        # whole rule turns itself off -- `-verbose` says
        #   Rule "shellcheck" was disabled: exec: "shellcheck": ... not in $PATH
        # and actionlint then exits 0 on a script full of problems. Verified
        # both ways with a fixture workflow: SC2086 reported with the binary
        # present, "Found total 0 errors" with it removed.
        # The hosted runners ship shellcheck preinstalled, so this worked while
        # the lint job ran on a bare runner and went quiet when it moved into
        # this image -- silently, because a disabled rule looks like a clean one.
        shellcheck \
        # Python (emsdk invokes `python`; noble only ships python3).
        # 3.12 gives `tomllib` in the stdlib, which is what tools/configure.py
        # parses rmp.toml with — no pip, nothing downloaded.
        python3 \
        python-is-python3 \
        # Pillow, for generating the Android launcher icons from the single
        # source PNG in the config. The Android job runs entirely inside this
        # container, so there is no host step to escape to, and PNG decoding is
        # not in the stdlib. From the apt snapshot, so it stays frozen.
        python3-pil \
        # PyYAML, for the framework's tools/workflow_check.sh: it parses every
        # workflow to prove each reusable-workflow call grants the permissions
        # its callee declares. Without it that gate printed "skip" and went
        # green, which is how a run with zero jobs and no logs gets shipped.
        # From the apt snapshot, so it stays frozen like everything else.
        python3-yaml \
        # pip, for the pinned clang tooling below. The hosted runners have it
        # preinstalled and this image did not, which is why the first attempt
        # died on `pip3: not found` -- a difference that only shows up here.
        python3-pip \
        # raylib desktop runtime/build deps (X11 + GL)
        libx11-dev \
        libxrandr-dev \
        libxi-dev \
        libxcursor-dev \
        libxinerama-dev \
        libgl1-mesa-dev \
        libwayland-dev \
        libxkbcommon-dev \
        wayland-protocols \
        extra-cmake-modules \
        # DRM/KMS: straight to the screen through the kernel, no X11 and no
        # Wayland. The linux-drm job used to apt-get these at job time, which is
        # exactly the download that takes a pipeline down on a bad day.
        libdrm-dev \
        libgbm-dev \
        libegl1-mesa-dev \
        libgles2-mesa-dev \
        # Headless X server + Mesa software GL for the CI runtime smoke tests
        # (runs the game with no physical display; llvmpipe renders in software).
        xvfb \
        # xauth is only a *Recommends* of xvfb, and everything here is installed
        # with --no-install-recommends: without it `xvfb-run` dies on
        # "xauth: command not found" and both Linux render jobs fail twenty
        # minutes in. Named explicitly so package resolution cannot drop it.
        xauth \
        libgl1-mesa-dri \
        # Cross toolchains (Linux ARM64 + RISC-V) + qemu for running foreign bins
        gcc-aarch64-linux-gnu \
        g++-aarch64-linux-gnu \
        gcc-riscv64-linux-gnu \
        g++-riscv64-linux-gnu \
        # The Windows build made on Linux (the framework's `rmp build windows`):
        # MinGW-w64's GCC, both thread models, its binutils and windres, and
        # the Windows headers and import libraries it links against.
        mingw-w64 \
        # clang-cl, which `rmp build windows clang-cl` drives, is LLVM 18's own
        # (/usr/lib/llvm-18/bin/clang-cl, which Ubuntu ships in clang-tools-18,
        # not in clang-18); lld-link links what it writes. Microsoft's CRT and SDK are NOT here: their licence
        # does not allow redistributing them, so rmp downloads them on the
        # developer's machine with xwin (below), after the licence is accepted.
        clang-tools-18 \
        # clangd, for the editor of the framework's and every game's
        # .devcontainer, which is this image.
        clangd-18 \
        lld-18 \
        lld \
        qemu-user-static \
        # JDK for Android builds
        openjdk-17-jdk-headless \
    && rm -rf /var/lib/apt/lists/*

# ---------------------------------------------------------------------------
# Mull (pinned + verified), both architectures
# ---------------------------------------------------------------------------
# Installed with apt rather than dpkg, so its Depends (libllvm18,
# libclang-cpp18) resolve from the same snapshot as everything else. Gives
# mull-runner-18 and the clang plugin /usr/lib/mull-ir-frontend-18.
#
# The plugin is loaded INTO clang, so an LLVM mismatch is not a warning, it is
# a plugin that fails to load or misbehaves. Hence the assertion: the LLVM this
# .deb was built for, the LLVM apt installed and the clang on PATH must be one
# version.
# Mull, mutation testing for C and C++. It is a clang pass plugin, so it is
# built per LLVM release and has to be the one for the clang this image
# compiles with: noble's clang is 18.1.3, and so are the llvm-18 and
# libclang-rt-18-dev the apt list installs. The install step refuses a Mull
# built for any other LLVM.
ARG MULL_VERSION=0.34.1
ARG MULL_LLVM_VERSION=18.1.3
ARG MULL_SHA256_X86_64=983ea9c84ecab621414d5442a66c1a1ce4127491b79d42fd5e2fd6fe01d02699
ARG MULL_SHA256_AARCH64=598d17a5b5304f5eae7492bd4269e9f5a57dcffc1c4a40af75336c9a8a1ef5ad
RUN set -eux; \
    case "$TARGETARCH" in \
        arm64) mull_arch=aarch64; sha="$MULL_SHA256_AARCH64" ;; \
        *)     mull_arch=amd64;   sha="$MULL_SHA256_X86_64"  ;; \
    esac; \
    curl -fsSL \
        "https://github.com/mull-project/mull/releases/download/${MULL_VERSION}/Mull-18-${MULL_VERSION}-LLVM-${MULL_LLVM_VERSION}-ubuntu-${mull_arch}-24.04.deb" \
        -o /tmp/mull.deb; \
    echo "${sha}  /tmp/mull.deb" | sha256sum -c -; \
    apt-get update; \
    apt-get install -y --no-install-recommends /tmp/mull.deb; \
    rm -rf /tmp/mull.deb /var/lib/apt/lists/*; \
    test "$(llvm-config-18 --version)" = "${MULL_LLVM_VERSION}"; \
    clang --version | grep -q "clang version ${MULL_LLVM_VERSION} "; \
    mull-runner-18 --version | grep -q "LLVM: ${MULL_LLVM_VERSION}"; \
    test -f /usr/lib/mull-ir-frontend-18

# ---------------------------------------------------------------------------
# RISC-V cross-build support (amd64 only): riscv64 X11/GL dev libraries.
# The snapshot host carries every architecture, so unlike the old ports.ubuntu
# split this needs nothing but `dpkg --add-architecture`.
# ---------------------------------------------------------------------------
RUN if [ "$TARGETARCH" = "amd64" ]; then set -eux; \
        dpkg --add-architecture riscv64; \
        apt-get update; \
        # RISC-V is a first-class target: install its X11/GL stack and FAIL the
        # build if it is not present (no silent degradation).
        apt-get install -y --no-install-recommends \
            libc6:riscv64 libbsd0:riscv64 libzstd1:riscv64 zlib1g:riscv64 \
            libicu74:riscv64 libedit2:riscv64 libelf1t64:riscv64 libxml2:riscv64 \
            libx11-dev:riscv64 libxrandr-dev:riscv64 libxi-dev:riscv64 \
            libxcursor-dev:riscv64 libxinerama-dev:riscv64 libgl1-mesa-dev:riscv64; \
        dpkg-query -W -f='${Status}\n' libx11-dev:riscv64 | grep -q "install ok installed"; \
        dpkg-query -W -f='${Status}\n' libgl1-mesa-dev:riscv64 | grep -q "install ok installed"; \
        echo "OK: riscv64 multiarch X11/GL libs installed"; \
        rm -rf /var/lib/apt/lists/*; \
    fi

# ---------------------------------------------------------------------------
# Wine (amd64 only): `rmp run windows` starts the .exe the MinGW or clang-cl
# cross build made, here, to see it boot. There is no Wine for x86 programs on
# an arm64 Linux, so the arm64 image has none, and rmp says so there.
# ---------------------------------------------------------------------------
RUN if [ "$TARGETARCH" = "amd64" ]; then set -eux; \
        apt-get update; \
        apt-get install -y --no-install-recommends wine64; \
        rm -rf /var/lib/apt/lists/*; \
        # Ubuntu's wine64 puts its launcher in /usr/lib/wine and nothing on
        # PATH; the `wine` that would be there comes with the 32-bit half.
        ln -s /usr/lib/wine/wine64 /usr/local/bin/wine64; \
        wine64 --version; \
    fi

# ---------------------------------------------------------------------------
# tcc, the Tiny C Compiler, for the framework's fast Debug builds of C (raylib,
# GLFW, RGFW, miniaudio...): a 0.9.28rc from tcc's own repository at one
# commit, since tcc's last release, 0.9.27, is from 2017 and what Ubuntu ships
# is a 2020 snapshot that writes no DWARF and no unwind tables. The commit IS
# the pin: git checks every object against it. The framework's cmake/tcc.cmake
# says what tcc needs to link with everyone else's code, and uses it on x86-64
# Linux only; it is built on arm64 too, where it compiles, so the image is the
# same list on both.
# ---------------------------------------------------------------------------
# tcc: one commit of tcc's repository, the branch it develops on (`mob`).
ARG TCC_COMMIT=e23dabed154a8495f3ac1ff3cc9d04fa1c207893
RUN set -eux; \
    mkdir /tmp/tcc; cd /tmp/tcc; \
    git init -q; \
    git fetch -q --depth 1 https://github.com/TinyCC/tinycc "${TCC_COMMIT}"; \
    git checkout -q FETCH_HEAD; \
    test "$(git rev-parse HEAD)" = "${TCC_COMMIT}"; \
    ./configure --prefix=/opt/tcc; \
    make -j"$(nproc)"; \
    make install; \
    ln -s /opt/tcc/bin/tcc /usr/local/bin/tcc; \
    cd /; rm -rf /tmp/tcc; \
    tcc -v

# ---------------------------------------------------------------------------
# xwin, which downloads Microsoft's C runtime and Windows SDK for clang-cl on
# the developer's own machine (`rmp build windows clang-cl`), once, after they
# accept Microsoft's licence. The tool is here; what it downloads never is.
# ---------------------------------------------------------------------------
# xwin, from its GitHub release, pinned by the sha256 of each architecture's tarball.
ARG XWIN_VERSION=0.10.0
ARG XWIN_SHA256_X86_64=d870eb4b2f390878af6da1ccd3cf321d22fcb72720984853b4be732ae597fc88
ARG XWIN_SHA256_AARCH64=6d56d28537a86f37aa3d041318898f25ee3100c6b6ec332ad873c28faf37be23
RUN set -eux; \
    case "$TARGETARCH" in \
        arm64) arch=aarch64; sha="$XWIN_SHA256_AARCH64" ;; \
        *)     arch=x86_64;  sha="$XWIN_SHA256_X86_64"  ;; \
    esac; \
    name="xwin-${XWIN_VERSION}-${arch}-unknown-linux-musl"; \
    curl -fsSL "https://github.com/Jake-Shadle/xwin/releases/download/${XWIN_VERSION}/${name}.tar.gz" \
        -o /tmp/xwin.tar.gz; \
    got="$(sha256sum /tmp/xwin.tar.gz | cut -d' ' -f1)"; \
    if [ "$got" != "$sha" ]; then \
        echo "FAIL: xwin ${XWIN_VERSION} ${arch}: sha256 ${got}, pinned ${sha}" >&2; \
        exit 1; \
    fi; \
    tar -xzf /tmp/xwin.tar.gz -C /tmp; \
    install -m 0755 "/tmp/${name}/xwin" /usr/local/bin/xwin; \
    rm -rf /tmp/xwin.tar.gz "/tmp/${name}"; \
    xwin --version

# ---------------------------------------------------------------------------
# CMake (pinned + verified; replaces distro version)
# ---------------------------------------------------------------------------
ARG CMAKE_VERSION=3.30.3
ARG CMAKE_SHA256_X86_64=4a5864e9ff0d7945731fe6d14afb61490bf0ec154527bc3af0456bd8fa90decb
ARG CMAKE_SHA256_AARCH64=420f17c58de4ed8b53c1055a34318aec5c06d94b04dac9dd3c72861dfdc99d52
RUN set -eux; \
    case "$TARGETARCH" in \
        arm64) arch=aarch64; sha="$CMAKE_SHA256_AARCH64" ;; \
        *)     arch=x86_64;  sha="$CMAKE_SHA256_X86_64"  ;; \
    esac; \
    curl -fsSL "https://github.com/Kitware/CMake/releases/download/v${CMAKE_VERSION}/cmake-${CMAKE_VERSION}-linux-${arch}.tar.gz" \
        -o /tmp/cmake.tar.gz; \
    echo "${sha}  /tmp/cmake.tar.gz" | sha256sum -c -; \
    tar -xzf /tmp/cmake.tar.gz -C /opt; \
    ln -s "/opt/cmake-${CMAKE_VERSION}-linux-${arch}" /opt/cmake; \
    rm /tmp/cmake.tar.gz
ENV PATH=/opt/cmake/bin:$PATH

# Where the warmed zig cache lives, so tools/linux_build.sh finds it instead of
# rebuilding libc++ on every job. Read-only to the build; zig writes anything
# new under it only if it can, and falls back to the user's own cache if not.
ENV ZIG_GLOBAL_CACHE_DIR=/opt/zig-cache

# ---------------------------------------------------------------------------
# Ninja (pinned + verified)
# ---------------------------------------------------------------------------
ARG NINJA_VERSION=1.12.1
ARG NINJA_SHA256_X86_64=6f98805688d19672bd699fbbfa2c2cf0fc054ac3df1f0e6a47664d963d530255
ARG NINJA_SHA256_AARCH64=5c25c6570b0155e95fce5918cb95f1ad9870df5768653afe128db822301a05a1
RUN set -eux; \
    case "$TARGETARCH" in \
        arm64) ninja_asset=ninja-linux-aarch64.zip; sha="$NINJA_SHA256_AARCH64" ;; \
        *)     ninja_asset=ninja-linux.zip;         sha="$NINJA_SHA256_X86_64"  ;; \
    esac; \
    curl -fsSL "https://github.com/ninja-build/ninja/releases/download/v${NINJA_VERSION}/${ninja_asset}" \
        -o /tmp/ninja.zip; \
    echo "${sha}  /tmp/ninja.zip" | sha256sum -c -; \
    unzip /tmp/ninja.zip -d /usr/local/bin; \
    chmod +x /usr/local/bin/ninja; \
    rm /tmp/ninja.zip; \
    ninja --version

# ---------------------------------------------------------------------------
# UPX (pinned + verified)
# ---------------------------------------------------------------------------
# UPX, for [upx] in the .toml. In the image rather than downloaded per job for
# the reason in the framework's CLAUDE.md: a download that fails on a bad day
# takes the whole pipeline with it, and that is what the image is for.
ARG UPX_VERSION=5.2.0
ARG UPX_SHA256_X86_64=3db5d3294707439db97866feab8d75d800f028f48481a40547411824da4288a1
ARG UPX_SHA256_AARCH64=55d48a61e8ffd17152db871c855376cba7f08e830b37799d0947a16dff8ec36c
RUN set -eux; \
    case "$TARGETARCH" in \
        arm64) upx_arch=arm64;  sha="$UPX_SHA256_AARCH64" ;; \
        *)     upx_arch=amd64;  sha="$UPX_SHA256_X86_64"  ;; \
    esac; \
    name="upx-${UPX_VERSION}-${upx_arch}_linux"; \
    curl -fsSL "https://github.com/upx/upx/releases/download/v${UPX_VERSION}/${name}.tar.xz" \
        -o /tmp/upx.tar.xz; \
    echo "${sha}  /tmp/upx.tar.xz" | sha256sum -c -; \
    tar -xJf /tmp/upx.tar.xz -C /tmp; \
    mv "/tmp/${name}/upx" /usr/local/bin/upx; \
    chmod +x /usr/local/bin/upx; \
    rm -rf /tmp/upx.tar.xz "/tmp/${name}"; \
    upx --version | head -1

# ---------------------------------------------------------------------------
# actionlint (pinned + verified). amd64 only.
# ---------------------------------------------------------------------------
# actionlint, for the lint job. amd64 only, which is what that job runs on.
ARG ACTIONLINT_VERSION=1.7.12
ARG ACTIONLINT_SHA256_X86_64=8aca8db96f1b94770f1b0d72b6dddcb1ebb8123cb3712530b08cc387b349a3d8
RUN set -eux; \
    if [ "$TARGETARCH" = "arm64" ]; then \
        echo "actionlint: amd64 only; skipping"; \
    else \
        curl -fsSL \
            "https://github.com/rhysd/actionlint/releases/download/v${ACTIONLINT_VERSION}/actionlint_${ACTIONLINT_VERSION}_linux_amd64.tar.gz" \
            -o /tmp/actionlint.tgz; \
        echo "${ACTIONLINT_SHA256_X86_64}  /tmp/actionlint.tgz" | sha256sum -c -; \
        tar -xzf /tmp/actionlint.tgz -C /usr/local/bin actionlint; \
        chmod +x /usr/local/bin/actionlint; \
        rm /tmp/actionlint.tgz; \
        actionlint --version; \
    fi

# ---------------------------------------------------------------------------
# clang-format / clang-tidy (pinned)
# ---------------------------------------------------------------------------
# Installed with --break-system-packages because this is a build image with one
# Python and no other tenant: a venv here would only add a path for every job to
# remember.
# clang-format and clang-tidy for the lint job, from PyPI because that is the
# only place they are published at a pinned patch version -- distro packages
# move. These MUST match clang_format/clang_tidy in the framework's
# thirdparty/FROZEN_VERSIONS.md; versions_check.sh compares them.
ARG CLANG_TOOLS_VERSION=23.1.8
RUN set -eux; \
    python3 -m pip install --no-cache-dir --break-system-packages \
        "clang-format==${CLANG_TOOLS_VERSION}" \
        "clang-tidy==${CLANG_TOOLS_VERSION}"; \
    clang-format --version; \
    clang-tidy --version | head -2

# ---------------------------------------------------------------------------
# 32-bit C and C++ (amd64 only): the framework's tests as a 32-bit program
# ---------------------------------------------------------------------------
# The web and armv7 Android have 32-bit pointers and sizes, and a size that
# overflows there and nowhere else was in the framework until its tests were
# built with -m32 (`rmp test bits32`). The 32-bit libgcc and libstdc++ of gcc
# 13, which clang -m32 links with too, and a 32-bit libc; compiler-rt's i386
# sanitizers come with libclang-rt-18-dev above.
#
# g++-13-multilib and not g++-multilib: that one conflicts with every cross
# gcc of this image, over the /usr/include/asm it links. An arm64 machine has
# no 32-bit x86 to run, so the arm64 image has none of it.
RUN if [ "$TARGETARCH" = "amd64" ]; then set -eux; \
        apt-get update; \
        apt-get install -y --no-install-recommends g++-13-multilib; \
        rm -rf /var/lib/apt/lists/*; \
        aarch64-linux-gnu-g++ --version | head -1; \
        riscv64-linux-gnu-g++ --version | head -1; \
    fi

# ---------------------------------------------------------------------------
# ESBMC (pinned + verified), both architectures
# ---------------------------------------------------------------------------
# The bounded model checker behind the framework's `rmp test prove`: it proves a
# function right for every input there is, or gives the one it is wrong for.
# The project's own release, by the sha256 of each architecture's zip, whose one
# program is static: its LLVM and its solvers are inside, and neither the clang
# above nor Mull's LLVM is touched. Stripped, it is 200 MB; as it comes, 890.
#
# Its solvers are Z3, Bitwuzla, Boolector and cvc5 -- MIT and BSD, no
# non-commercial one (`esbmc --list-solvers`) -- and its licences are installed
# beside it, as CBMC's, which it is built on, asks of a binary.
ARG ESBMC_VERSION=8.9
ARG ESBMC_SHA256_X86_64=883c96da91183c53225a1b8d063e9351f8e7049c6add30d2eb6dbfe13add90c3
ARG ESBMC_SHA256_AARCH64=283c1b18052b7771de9361d01cc3855e46a4797681cf1e3e830e85dd6ae20c9f
RUN set -eux; \
    case "$TARGETARCH" in \
        arm64) name=esbmc-linux-armv8; sha="$ESBMC_SHA256_AARCH64" ;; \
        *)     name=esbmc-linux;       sha="$ESBMC_SHA256_X86_64"  ;; \
    esac; \
    curl -fsSL "https://github.com/esbmc/esbmc/releases/download/v${ESBMC_VERSION}/${name}.zip" \
        -o /tmp/esbmc.zip; \
    echo "${sha}  /tmp/esbmc.zip" | sha256sum -c -; \
    unzip -q /tmp/esbmc.zip -d /tmp/esbmc; \
    strip /tmp/esbmc/release/bin/esbmc; \
    install -m 0755 /tmp/esbmc/release/bin/esbmc /usr/local/bin/esbmc; \
    mkdir -p /usr/share/doc/esbmc; \
    cp /tmp/esbmc/release/license/* /usr/share/doc/esbmc/; \
    rm -rf /tmp/esbmc.zip /tmp/esbmc; \
    esbmc --version | grep -q "ESBMC version ${ESBMC_VERSION}\."

# ---------------------------------------------------------------------------
# SonarScanner CLI (pinned + checksummed)
# ---------------------------------------------------------------------------
# What sends the framework's code to SonarQube Cloud to be analysed. This is the
# scanner alone, which is free software (LGPL-3.0). SonarSource's analyzer of
# C++ and its build wrapper are not: the first is downloaded by the scanner from
# the server, in the run that uses it, and is never in this image; the second is
# not used at all, because the framework hands over its compile_commands.json.
#
# The zip with a Java of its own: the scanner wants 21, the Android build above
# wants 17, and with neither the scanner downloads one in every run.
ARG SONAR_SCANNER_VERSION=8.5.0.16571
ARG SONAR_SCANNER_SHA256_X86_64=62a200079f5ed38682e59ce5fb507f75b7a3c8dd672cfaf647be15a2406422cd
ARG SONAR_SCANNER_SHA256_AARCH64=7f6e2d95375765edcf02f370185f5d5976da55b3f8f3ef594d46f207abefb9d8
RUN set -eux; \
    case "$TARGETARCH" in \
        arm64) arch=aarch64; sha="$SONAR_SCANNER_SHA256_AARCH64" ;; \
        *)     arch=x64;     sha="$SONAR_SCANNER_SHA256_X86_64"  ;; \
    esac; \
    name="sonar-scanner-cli-${SONAR_SCANNER_VERSION}-linux-${arch}.zip"; \
    curl -fsSL "https://binaries.sonarsource.com/Distribution/sonar-scanner-cli/${name}" \
        -o /tmp/sonar.zip; \
    echo "${sha}  /tmp/sonar.zip" | sha256sum -c -; \
    unzip -q /tmp/sonar.zip -d /tmp/sonar; \
    mv "/tmp/sonar/sonar-scanner-${SONAR_SCANNER_VERSION}-linux-${arch}" /opt/sonar-scanner; \
    ln -s /opt/sonar-scanner/bin/sonar-scanner /usr/local/bin/sonar-scanner; \
    mkdir -p /usr/share/doc/sonar-scanner; \
    cp /usr/share/common-licenses/LGPL-3 /usr/share/common-licenses/GPL-3 /usr/share/doc/sonar-scanner/; \
    printf '%s\n' \
        "SonarScanner CLI ${SONAR_SCANNER_VERSION}, Copyright SonarSource, LGPL-3.0, unmodified." \
        "Its source: https://github.com/SonarSource/sonar-scanner-cli/tree/${SONAR_SCANNER_VERSION}" \
        "The licences of the Java it brings are in /opt/sonar-scanner/jre/legal." \
        > /usr/share/doc/sonar-scanner/README; \
    rm -rf /tmp/sonar.zip /tmp/sonar; \
    sonar-scanner --version | grep -q "SonarScanner CLI ${SONAR_SCANNER_VERSION}\b"

# ---------------------------------------------------------------------------
# Python test tools (locked + hashed): Hypothesis, mutmut, pytest
# ---------------------------------------------------------------------------
# From python/requirements-ci.txt, a lock with every dependency pinned and the
# sha256 of every wheel it may install (see python/lock.py). --require-hashes
# makes a missing pin or a changed file a failed build; --only-binary=:all:
# means nothing is compiled here, so what is installed is what was hashed.
#
# PyYAML and Pygments are in the lock at the versions apt installed, and pip
# finds them already satisfied and leaves Debian's copies alone. The assertion
# after the install is what proves it: both still import from
# /usr/lib/python3/dist-packages, where apt put them.
COPY python/requirements-ci.txt /usr/local/share/rmp-image/requirements-ci.txt
RUN set -eux; \
    python3 -m pip install --no-cache-dir --break-system-packages \
        --require-hashes --only-binary=:all: \
        -r /usr/local/share/rmp-image/requirements-ci.txt; \
    python3 -c "import yaml, pygments; \
assert yaml.__file__.startswith('/usr/lib/python3/dist-packages/'), yaml.__file__; \
assert pygments.__file__.startswith('/usr/lib/python3/dist-packages/'), pygments.__file__"; \
    python3 -m pip check

# ---------------------------------------------------------------------------
# butler (pinned + verified). amd64 only.
# ---------------------------------------------------------------------------
# butler, for publishing to itch.io. amd64 only -- broth.itch.zone publishes no
# arm64 build, and the itch job is x64 anyway.
ARG BUTLER_VERSION=15.24.0
ARG BUTLER_SHA256_X86_64=bee1d708b5ed3dc7efcda3b5416ad5ca87a04d7e5fb6ebada510f3ba0cba3b69
RUN set -eux; \
    if [ "$TARGETARCH" = "arm64" ]; then \
        echo "butler: no arm64 build published; skipping"; \
    else \
        curl -fsSL --retry 5 --retry-delay 3 \
            "https://broth.itch.zone/butler/linux-amd64/${BUTLER_VERSION}/archive/default" \
            -o /tmp/butler.zip; \
        echo "${BUTLER_SHA256_X86_64}  /tmp/butler.zip" | sha256sum -c -; \
        unzip -q /tmp/butler.zip -d /opt/butler; \
        chmod +x /opt/butler/butler; \
        ln -s /opt/butler/butler /usr/local/bin/butler; \
        rm /tmp/butler.zip; \
        butler -V; \
    fi

# ---------------------------------------------------------------------------
# Zig (pinned + verified), and its libc++ built ahead of time
# ---------------------------------------------------------------------------
# WHY IT IS IN THE IMAGE. tools/linux_build.sh downloads it otherwise, which
# works but costs ~45 MB on every Linux job.
#
# WHY THE CACHE IS WARMED, which is the larger half: the first time zig c++
# targets a triple it compiles its bundled libc++ from source. That is a minute
# of build time and about 3400 warnings from libc++'s own sources — noise that
# is not about the project and that no flag on our command line can reach,
# because the compilation happens inside zig. Doing it here means the runner
# never sees it.
#
# ZIG_GLOBAL_CACHE_DIR is exported below so the cache built here is the cache
# the build finds.
# Zig, used ONLY as a C/C++ cross-compiler for the Linux targets, so the shipped
# binary can ask for an older glibc than this image has. See [linux] glibc in
# rmp.toml and tools/linux_build.sh.
ARG ZIG_VERSION=0.16.0
ARG ZIG_SHA256_X86_64=70e49664a74374b48b51e6f3fdfbf437f6395d42509050588bd49abe52ba3d00
ARG ZIG_SHA256_AARCH64=ea4b09bfb22ec6f6c6ceac57ab63efb6b46e17ab08d21f69f3a48b38e1534f17
# The glibc the cache is warmed for. It has to match the project's default,
# because warming for the wrong one buys nothing.
ARG ZIG_WARM_GLIBC=2.28
RUN set -eux; \
    case "$TARGETARCH" in \
        arm64) zig_arch=aarch64; sha="$ZIG_SHA256_AARCH64" ;; \
        *)     zig_arch=x86_64;  sha="$ZIG_SHA256_X86_64"  ;; \
    esac; \
    name="zig-${zig_arch}-linux-${ZIG_VERSION}"; \
    curl -fsSL "https://ziglang.org/download/${ZIG_VERSION}/${name}.tar.xz" -o /tmp/zig.tar.xz; \
    echo "${sha}  /tmp/zig.tar.xz" | sha256sum -c -; \
    tar -xJf /tmp/zig.tar.xz -C /opt; \
    mv "/opt/${name}" /opt/zig; \
    ln -s /opt/zig/zig /usr/local/bin/zig; \
    rm /tmp/zig.tar.xz; \
    zig version; \
    printf '#include <string>\n#include <vector>\nint main(){return 0;}\n' > /tmp/warm.cpp; \
    ZIG_GLOBAL_CACHE_DIR=/opt/zig-cache \
      zig c++ -target "${zig_arch}-linux-gnu.${ZIG_WARM_GLIBC}" -O2 \
      /tmp/warm.cpp -o /tmp/warm 2>/dev/null; \
    /tmp/warm; \
    rm -f /tmp/warm /tmp/warm.cpp; \
    chmod -R a+rX /opt/zig-cache

# ---------------------------------------------------------------------------
# Emscripten (Web). Installed for both amd64 and arm64.
#
# Fetched by commit: `git clone --depth 1 --branch <sha>` does NOT work, git
# only accepts refs for --branch. init + fetch <sha> + checkout FETCH_HEAD is
# the shallow-clone-a-commit idiom.
# ---------------------------------------------------------------------------
# emsdk pinned by COMMIT, not by tag: `--branch <sha>` is not a thing (git only
# accepts refs there), so the install below fetches the commit explicitly.
# ca7b40ae = tag 3.1.61.
ARG EMSDK_COMMIT=ca7b40ae222a2d8763b6ac845388744b0e57cfb7
ARG EMSCRIPTEN_VERSION=3.1.61
RUN set -eux; \
    mkdir -p ${EMSDK_HOME}; \
    cd ${EMSDK_HOME}; \
    git init -q .; \
    git remote add origin https://github.com/emscripten-core/emsdk.git; \
    git fetch --depth 1 origin ${EMSDK_COMMIT}; \
    git checkout -q FETCH_HEAD; \
    ./emsdk install ${EMSCRIPTEN_VERSION}; \
    ./emsdk activate ${EMSCRIPTEN_VERSION}; \
    ${EMSDK_HOME}/upstream/emscripten/emcc --version
ENV EMSDK=${EMSDK_HOME} \
    PATH=${EMSDK_HOME}:${EMSDK_HOME}/upstream/emscripten:$PATH

# ---------------------------------------------------------------------------
# Android SDK/NDK. NDK host binaries are x86_64-only, so skip on arm64.
# ---------------------------------------------------------------------------
# Android. platform 36 = Android 16, required by Google Play for every upload
# from 2026-08-31. NDK r28 aligns ELF segments to 16 KB by default, which Play
# also requires. cmake 3.31.6 is installed *into the SDK* so Gradle's
# externalNativeBuild resolves it there instead of accidentally binding to
# whatever /opt/cmake happens to be.
ARG ANDROID_CMDLINE_TOOLS=15859902
ARG ANDROID_CMDLINE_TOOLS_SHA256=4e4c464f145a7512b57d088ac6c278c03c9eea610886b35a5e0804e74eedf583
ARG ANDROID_PLATFORM=android-36
ARG ANDROID_BUILD_TOOLS=36.0.0
ARG ANDROID_NDK_VERSION=28.2.13676358
ARG ANDROID_SDK_CMAKE=3.31.6
RUN if [ "$TARGETARCH" = "amd64" ]; then set -eux; \
        curl -fsSL "https://dl.google.com/android/repository/commandlinetools-linux-${ANDROID_CMDLINE_TOOLS}_latest.zip" \
            -o /tmp/cmdtools.zip; \
        echo "${ANDROID_CMDLINE_TOOLS_SHA256}  /tmp/cmdtools.zip" | sha256sum -c -; \
        mkdir -p ${ANDROID_HOME}/cmdline-tools; \
        unzip -q /tmp/cmdtools.zip -d ${ANDROID_HOME}/cmdline-tools; \
        mv ${ANDROID_HOME}/cmdline-tools/cmdline-tools ${ANDROID_HOME}/cmdline-tools/latest; \
        rm /tmp/cmdtools.zip; \
        yes | ${ANDROID_HOME}/cmdline-tools/latest/bin/sdkmanager --licenses >/dev/null; \
        ${ANDROID_HOME}/cmdline-tools/latest/bin/sdkmanager \
            "platform-tools" \
            "platforms;${ANDROID_PLATFORM}" \
            "build-tools;${ANDROID_BUILD_TOOLS}" \
            "ndk;${ANDROID_NDK_VERSION}" \
            "cmake;${ANDROID_SDK_CMAKE}"; \
        # Fail the image build, not the CI job, if a package silently did not land.
        test -d "${ANDROID_HOME}/platforms/${ANDROID_PLATFORM}"; \
        test -d "${ANDROID_HOME}/build-tools/${ANDROID_BUILD_TOOLS}"; \
        test -d "${ANDROID_HOME}/ndk/${ANDROID_NDK_VERSION}"; \
        test -x "${ANDROID_HOME}/cmake/${ANDROID_SDK_CMAKE}/bin/cmake"; \
        echo "OK: Android SDK ${ANDROID_PLATFORM} / NDK ${ANDROID_NDK_VERSION} installed"; \
    else \
        echo "Skipping Android SDK on ${TARGETARCH} (NDK host is x86_64-only)"; \
    fi

ENV ANDROID_SDK_ROOT=${ANDROID_HOME} \
    ANDROID_NDK_VERSION=${ANDROID_NDK_VERSION} \
    ANDROID_NDK_HOME=${ANDROID_HOME}/ndk/${ANDROID_NDK_VERSION} \
    ANDROID_NDK_ROOT=${ANDROID_HOME}/ndk/${ANDROID_NDK_VERSION}
ENV PATH=${ANDROID_HOME}/cmdline-tools/latest/bin:${ANDROID_HOME}/platform-tools:$PATH

# ---------------------------------------------------------------------------
# Gradle home, warmed for an --offline Android build (amd64 only)
# ---------------------------------------------------------------------------
# WHY IT EXISTS. Every Android job used to download Gradle and every Maven
# dependency, ~6.5 minutes of it per run. _android.yml cached ~/.gradle, but in
# a container job that is /github/home while Java's user.home is /root, so the
# cache never held anything and was never saved (run 37247019962: "Path
# Validation Error ... no cache is being saved"). A download at job time is the
# thing this image exists to remove. GRADLE_USER_HOME points every user at the
# same place -- the job's root, and dev_shell.sh's --user $(id -u), which is
# why it is world-writable.
#
# HOW IT IS WARMED. The framework is fetched at GRADLE_WARM_COMMIT and built
# the way _android.yml builds it: configure.py --require-icons, a throwaway
# keystore, assembleDebug, then bundleRelease, each a --no-daemon build of its
# own. Twice: with AdMob on and with it off, because without
# play-services-ads, dependency resolution can settle on other androidx
# versions. Then the wrapper's 138 MB zip and the daemon logs go -- the
# unpacked distribution is what runs -- and BOTH variants are built again with
# --offline from a clean tree. Anything missing fails the image build here,
# not the first Android job after the bump.
#
# rmp-keep-cache.gradle turns Gradle's cache cleanup off. Without it, a
# --no-daemon build deletes what it has not touched for 30 days, so a month
# after publishing, an assembleDebug deletes the release-only artifacts and the
# bundleRelease --offline after it fails. Seen, not supposed: with the clock
# faked 60 days ahead (faketime) and the default cleanup, assembleDebug passed
# and bundleRelease --offline died in lintVitalAnalyzeRelease with "Could not
# download lint-gradle-31.13.2.jar ... No cached version available for offline
# mode"; the same two builds with this file both pass.
#
# rmp-warm.properties says what was warmed -- gradle, agp, play_services_ads and
# warm_commit, read from the clone with the regexes the framework's
# versions_check.sh uses -- and the manifest copies it. A game that adds a
# Gradle dependency of its own is not covered and fails --offline loudly.
#
# arm64 has no Android SDK (see above), so there the Gradle home is an empty,
# writable directory: the variable never points at nothing.
ENV GRADLE_USER_HOME=/opt/gradle-home
# The rmp commit whose Android build warms the Gradle home
# (amd64 only; see the Gradle section). A full SHA, for the same reason emsdk is
# pinned by one. Bump it when raymob's Gradle, AGP or dependencies change.
ARG GRADLE_WARM_COMMIT=259e1b349dfbb7a7c2e93523e6605656aefec458
RUN set -eux; \
    mkdir -p "$GRADLE_USER_HOME"; \
    if [ "$TARGETARCH" = "amd64" ]; then \
        mkdir -p "$GRADLE_USER_HOME/init.d"; \
        printf '%s\n' \
            '// From the rmp-image-build image: this Gradle home is warmed for' \
            '// --offline builds, and cleanup would delete what one build did not' \
            '// touch for 30 days -- which --offline cannot download back.' \
            'beforeSettings { settings ->' \
            '    settings.caches {' \
            '        cleanup = Cleanup.DISABLED' \
            '    }' \
            '}' \
            > "$GRADLE_USER_HOME/init.d/rmp-keep-cache.gradle"; \
        src=/tmp/rmp-warm; \
        git init -q "$src"; \
        git -C "$src" remote add origin https://github.com/omardev29/rmp.git; \
        git -C "$src" fetch -q --depth 1 origin "$GRADLE_WARM_COMMIT"; \
        git -C "$src" checkout -q FETCH_HEAD; \
        export ANDROID_KEYSTORE_FILE="$src/raymob/release.keystore" \
               ANDROID_KEYSTORE_PASSWORD=ci-throwaway \
               ANDROID_KEY_ALIAS=ci-throwaway \
               ANDROID_KEY_PASSWORD=ci-throwaway; \
        android_build() { \
            admob="$1"; shift; \
            git -C "$src" clean -fdxq; \
            git -C "$src" checkout -q -- .; \
            (cd "$src" && python3 tools/configure.py --require-icons); \
            sed -i "s/^admob\.enabled=.*/admob.enabled=${admob}/" "$src/raymob/generated.properties"; \
            grep -qx "admob.enabled=${admob}" "$src/raymob/generated.properties"; \
            keytool -genkeypair \
                -keystore "$ANDROID_KEYSTORE_FILE" -storetype PKCS12 \
                -alias ci-throwaway -keyalg RSA -keysize 2048 -validity 3650 \
                -storepass ci-throwaway -keypass ci-throwaway \
                -dname "CN=CI THROWAWAY NOT FOR PLAY, OU=CI, O=raylib-template, C=ZZ"; \
            (cd "$src/raymob" && ./gradlew "$@" assembleDebug --no-daemon); \
            (cd "$src/raymob" && ./gradlew "$@" bundleRelease --no-daemon); \
            test -n "$(find "$src/raymob/app/build/outputs/apk/debug" -name '*.apk')"; \
            test -n "$(find "$src/raymob/app/build/outputs/bundle/release" -name '*.aab')"; \
            git -C "$src" diff --exit-code; \
        }; \
        android_build true; \
        android_build false; \
        rm -f "$GRADLE_USER_HOME"/wrapper/dists/gradle-*-bin/*/gradle-*-bin.zip; \
        rm -rf "$GRADLE_USER_HOME/daemon"; \
        android_build true --offline; \
        android_build false --offline; \
        gradle_version="$(sed -nE 's#.*/gradle-([0-9.]+)-bin\.zip.*#\1#p' "$src/raymob/gradle/wrapper/gradle-wrapper.properties" | head -1)"; \
        agp_version="$(sed -nE "s/.*com\.android\.application' version '([^']+)'.*/\1/p" "$src/raymob/build.gradle" | head -1)"; \
        ads_version="$(sed -nE "s/.*play-services-ads:([0-9.]+)'.*/\1/p" "$src/raymob/app/build.gradle" | head -1)"; \
        test -n "$gradle_version"; \
        test -n "$agp_version"; \
        test -n "$ads_version"; \
        ls "$GRADLE_USER_HOME/wrapper/dists/gradle-${gradle_version}-bin/"*"/gradle-${gradle_version}/bin/gradle"; \
        printf '%s\n' \
            "# What this Gradle home was warmed with. Written by the rmp-image-build image." \
            "gradle=${gradle_version}" \
            "agp=${agp_version}" \
            "play_services_ads=${ads_version}" \
            "warm_commit=${GRADLE_WARM_COMMIT}" \
            > "$GRADLE_USER_HOME/rmp-warm.properties"; \
        rm -rf "$src" "$GRADLE_USER_HOME/daemon" "$GRADLE_USER_HOME/caches/build-cache-1"; \
        # AGP's per-user leftovers from the warm-up: a debug signing key and an
        # analytics opt-in. Neither belongs in an image; CI's HOME is
        # /github/home, where AGP makes its own.
        rm -f /root/.android/debug.keystore /root/.android/debug.keystore.lock \
              /root/.android/analytics.settings; \
        cat "$GRADLE_USER_HOME/rmp-warm.properties"; \
    else \
        echo "Gradle home: amd64 only (no Android SDK on ${TARGETARCH}); left empty"; \
    fi; \
    chmod -R a+rwX "$GRADLE_USER_HOME"; \
    du -sh "$GRADLE_USER_HOME"

# ---------------------------------------------------------------------------
# IKOS, from the stage above, and the clang it reads (amd64 only)
# ---------------------------------------------------------------------------
# IKOS 3.5 is made for LLVM 14 and reads that LLVM's bitcode alone, which only its own
# clang writes: clang-14 is here for that and for nothing else, beside LLVM 18, and no
# unversioned name of it is on PATH.
COPY --from=ikos /opt/ikos /opt/ikos
RUN if [ "$TARGETARCH" = "amd64" ]; then set -eux; \
        apt-get update; \
        apt-get install -y --no-install-recommends \
            clang-14 \
            libboost-filesystem1.83.0 libboost-thread1.83.0 \
            libgmp10 libgmpxx4ldbl libmpfr6 libsqlite3-0 libtbb12 libtinfo6; \
        rm -rf /var/lib/apt/lists/*; \
        ln -s /opt/ikos/bin/ikos-pp /opt/ikos/bin/ikos-analyzer /usr/local/bin/; \
        if ldd /opt/ikos/bin/ikos-pp /opt/ikos/bin/ikos-analyzer | grep "not found"; then exit 1; fi; \
        ikos-analyzer --version | grep -q "LLVM version 14\."; \
        clang --version | grep -q "clang version 18\."; \
    fi

# ---------------------------------------------------------------------------
# Build manifest. Every containerised CI job cats this as its first step, so a
# failing log always says exactly which toolchain produced it. It is also what
# the template's tools/versions_check.sh compares against.
#
# The keys for what came from apt or pip -- llvm, cppcheck, mull, hypothesis,
# mutmut, pytest -- are read from the installed tool, not copied from an ARG,
# so the manifest says what IS in the image. The Gradle keys exist on amd64
# only, copied from rmp-warm.properties; on arm64 they are absent rather than
# faked. Every value must be non-empty (a version that read nothing is a
# broken image, not an unknown one) and the file must parse as JSON.
# ---------------------------------------------------------------------------
RUN set -eux; \
    kv() { printf '  "%s": "%s",\n' "$1" "$2"; }; \
    pyver() { python3 -c 'import importlib.metadata, sys; print(importlib.metadata.version(sys.argv[1]))' "$1"; }; \
    warm() { sed -nE "s/^$1=(.*)$/\1/p" "$GRADLE_USER_HOME/rmp-warm.properties"; }; \
    { \
      echo '{'; \
      kv arch                  "${TARGETARCH}"; \
      kv apt_snapshot          "${APT_SNAPSHOT}"; \
      kv ubuntu                "24.04"; \
      kv cmake                 "${CMAKE_VERSION}"; \
      kv zig                   "${ZIG_VERSION}"; \
      kv zig_warm_glibc        "${ZIG_WARM_GLIBC}"; \
      kv upx                   "${UPX_VERSION}"; \
      kv actionlint            "${ACTIONLINT_VERSION}"; \
      kv clang_tools           "${CLANG_TOOLS_VERSION}"; \
      kv butler                "${BUTLER_VERSION}"; \
      kv ninja                 "${NINJA_VERSION}"; \
      kv emscripten            "${EMSCRIPTEN_VERSION}"; \
      kv emsdk_commit          "${EMSDK_COMMIT}"; \
      kv llvm                  "$(llvm-config-18 --version)"; \
      kv tcc_commit            "${TCC_COMMIT}"; \
      kv tcc                   "$(tcc -v | sed -nE 's/^tcc version ([^ ]+).*/\1/p')"; \
      kv xwin                  "${XWIN_VERSION}"; \
      kv mingw_gcc             "$(x86_64-w64-mingw32-gcc-posix -dumpfullversion)"; \
      kv lld                   "$(ld.lld-18 --version | sed -nE 's/^.*LLD ([0-9.]+).*/\1/p')"; \
      if [ "$TARGETARCH" = "amd64" ]; then \
        kv wine                "$(wine64 --version | sed -nE 's/^wine-([^ ]+).*/\1/p')"; \
      fi; \
      kv cppcheck              "$(cppcheck --version | sed -nE 's/^Cppcheck ([0-9.]+)$/\1/p')"; \
      kv valgrind              "$(valgrind --version | sed -nE 's/^valgrind-([0-9.]+)$/\1/p')"; \
      kv mull                  "$(mull-runner-18 --version | sed -nE 's/^mull-runner ([0-9.]+)$/\1/p')"; \
      kv esbmc                 "$(esbmc --version | sed -nE 's/^ESBMC version ([0-9]+\.[0-9]+)\..*/\1/p')"; \
      kv sonar_scanner         "$(sonar-scanner --version 2>/dev/null | sed -nE 's/.*SonarScanner CLI ([0-9.]+).*/\1/p')"; \
      if [ "$TARGETARCH" = "amd64" ]; then \
        kv ikos                "${IKOS_VERSION}"; \
        kv apron               "${APRON_VERSION}"; \
        kv ikos_llvm           "$(clang-14 --version | sed -nE 's/^.*clang version ([0-9.]+).*/\1/p')"; \
      fi; \
      kv hypothesis            "$(pyver hypothesis)"; \
      kv mutmut                "$(pyver mutmut)"; \
      kv pytest                "$(pyver pytest)"; \
      if [ "$TARGETARCH" = "amd64" ]; then \
        kv gradle              "$(warm gradle)"; \
        kv agp                 "$(warm agp)"; \
        kv play_services_ads   "$(warm play_services_ads)"; \
        kv gradle_warm_commit  "$(warm warm_commit)"; \
      fi; \
      kv android_cmdline_tools "${ANDROID_CMDLINE_TOOLS}"; \
      kv android_platform      "${ANDROID_PLATFORM}"; \
      kv android_build_tools   "${ANDROID_BUILD_TOOLS}"; \
      kv android_ndk           "${ANDROID_NDK_VERSION}"; \
      printf '  "%s": "%s"\n' android_sdk_cmake "${ANDROID_SDK_CMAKE}"; \
      echo '}'; \
    } > /etc/rmp-image-build.json; \
    cat /etc/rmp-image-build.json; \
    python3 -m json.tool /etc/rmp-image-build.json > /dev/null; \
    if grep -n '": ""' /etc/rmp-image-build.json; then \
        echo "FAIL: a manifest key above read an empty version" >&2; \
        exit 1; \
    fi

WORKDIR /work

# Smoke check so a broken image fails at build time, not at CI time.
#
# The rule is: every tool a CI job invokes gets invoked HERE, because the
# alternative is finding out twenty minutes into a matrix, on a change that
# touched game code. This list used to be compilers only, so it never exercised
# `xvfb-run` (both Linux render jobs), `objdump` (glibc_check.sh and three
# static gates), `upx`, `zip`, `pkg-config`, or clang-format/clang-tidy (the
# whole lint job) -- all installed, none of them ever proven to run.
#
# WHY THE `check` HELPER AND NOT `tool --version | head -1`. A pipe throws the
# exit status away: /bin/sh on noble is dash, which has no `set -o pipefail`, so
# `zip -v | head -1` exits 0 even when zip is not installed at all -- it prints
# "not found" and the build goes green. That is the same shape as the
# RAY_TEST_BOOT_OK bug in the framework's CLAUDE.md: a marker that only ever
# prints is not a gate. `check` runs the command, keeps its exit status, and
# only then trims the output for the log. (Reaching for `set -o pipefail`
# instead would trade this bug for SIGPIPE flakes, because `head` exiting early
# kills the writer.)
#
# The Python assertions matter as much as the compilers: tools/configure.py
# needs `tomllib` to read the config at all, Pillow to produce the Android
# launcher icons, and PyYAML for tools/workflow_check.sh's permission gate.
# Without them a job fails halfway through instead of the image failing here.
#
# actionlint, butler and the Android SDK/NDK are amd64-only by construction
# (see their install steps), so they are checked under TARGETARCH.
#
# THE TEST TOOLCHAIN (smoke/) is exercised the same way, and each piece has to
# DO its job, not print a banner: a profiled binary is built, run, merged and
# reported; cppcheck must refuse an out-of-bounds write and accept clean C++20;
# ESBMC must prove a read right for every index and refuse the one that is a
# step too far;
# a sanitized binary must run clean AND be stopped by each sanitizer on the
# mistake it exists for; libFuzzer must finish 100 runs; Mull must report the
# one mutant smoke/mull.c leaves alive; mutmut must report the mutant only a
# Hypothesis property can kill. `expect` and `refuse` are `check` plus the text
# the output has to contain -- with exit 0 and non-zero respectively.
#
# All of it runs on both architectures: each is built on a runner of its own
# architecture (.github/workflows/docker-image.yaml), so nothing here is
# emulated. Under QEMU, which built arm64 until 2026-10, ASan's shadow memory
# did not map and the arm64 binaries were only linked.
COPY smoke/ /tmp/rmp-smoke/
RUN set -eu; \
    check() { \
        label="$1"; shift; \
        if ! out="$("$@" 2>&1)"; then \
            echo "SMOKE FAIL: ${label}: $* exited non-zero" >&2; \
            printf '%s\n' "$out" >&2; \
            return 1; \
        fi; \
        printf '  ok  %-14s %s\n' "$label" "$(printf '%s' "$out" | head -1)"; \
    }; \
    expect() { \
        label="$1"; want="$2"; shift 2; \
        if ! out="$("$@" 2>&1)"; then \
            echo "SMOKE FAIL: ${label}: $* exited non-zero" >&2; \
            printf '%s\n' "$out" >&2; \
            return 1; \
        fi; \
        case "$out" in \
            *"$want"*) printf '  ok  %-14s %s\n' "$label" "$want" ;; \
            *) echo "SMOKE FAIL: ${label}: $* printed no \"${want}\"" >&2; \
               printf '%s\n' "$out" >&2; \
               return 1 ;; \
        esac; \
    }; \
    refuse() { \
        label="$1"; want="$2"; shift 2; \
        if out="$("$@" 2>&1)"; then \
            echo "SMOKE FAIL: ${label}: $* exited 0; it had to be stopped with \"${want}\"" >&2; \
            printf '%s\n' "$out" >&2; \
            return 1; \
        fi; \
        case "$out" in \
            *"$want"*) printf '  ok  %-14s refused: %s\n' "$label" "$want" ;; \
            *) echo "SMOKE FAIL: ${label}: $* failed, but not with \"${want}\"" >&2; \
               printf '%s\n' "$out" >&2; \
               return 1 ;; \
        esac; \
    }; \
    check cmake        cmake --version; \
    check ninja        ninja --version; \
    check zig          zig version; \
    check gcc          gcc --version; \
    check clang        clang --version; \
    check gcc-aarch64  aarch64-linux-gnu-gcc --version; \
    check gcc-riscv64  riscv64-linux-gnu-gcc --version; \
    check emcc         emcc --version; \
    check java         java -version; \
    check objdump      objdump --version; \
    check upx          upx --version; \
    check pkg-config   pkg-config --version; \
    check clang-format clang-format --version; \
    check clang-tidy   clang-tidy --version; \
    check ccache       ccache --version; \
    check shellcheck   shellcheck --version; \
    check qemu-riscv64 qemu-riscv64-static -version; \
    check tcc          tcc -v; \
    check mingw-gcc    x86_64-w64-mingw32-gcc-posix --version; \
    check mingw-g++    x86_64-w64-mingw32-g++-posix --version; \
    check windres      x86_64-w64-mingw32-windres --version; \
    check clang-cl     /usr/lib/llvm-18/bin/clang-cl --version; \
    check lld-link     /usr/lib/llvm-18/bin/lld-link --version; \
    check clangd       /usr/lib/llvm-18/bin/clangd --version; \
    check xwin         xwin --version; \
    # The DRM/KMS targets configure against exactly these four modules. A -dev
    # package that silently did not land is a cmake failure on a runner instead.
    check drm-headers  pkg-config --exists libdrm gbm egl glesv2; \
    # zip, exercised for real: `zip -v` prints a banner whether or not the tool
    # can actually write an archive, and the packaging steps need the writing
    # half. Round-trip through unzip, which those steps also use.
    printf 'smoke\n' > /tmp/smoke.txt; \
    check zip          zip -q -j /tmp/smoke.zip /tmp/smoke.txt; \
    check unzip        unzip -t /tmp/smoke.zip; \
    rm -f /tmp/smoke.txt /tmp/smoke.zip; \
    # xvfb-run STARTED, not merely present on PATH: it shells out to xauth and
    # to Xvfb, and either one being absent only shows up when it runs.
    check xvfb-run     xvfb-run -a -s "-screen 0 64x64x24" true; \
    check tomllib      python3 -c "import sys, tomllib; print('python', '.'.join(map(str, sys.version_info[:3])), '+ tomllib')"; \
    check pillow       python3 -c "import PIL; print('pillow', PIL.__version__)"; \
    check pyyaml       python3 -c "import yaml; print('pyyaml', yaml.__version__)"; \
    check llvm-cov     llvm-cov --version; \
    check llvm-profdata llvm-profdata --version; \
    check cppcheck     cppcheck --version; \
    check valgrind-v   valgrind --version; \
    check file         file --brief /bin/sh; \
    check mull-runner  mull-runner-18 --version; \
    check esbmc-v      esbmc --version; \
    check sonar-v      sonar-scanner --version; \
    check py-test      python3 -c "import hypothesis, mutmut, pytest; print('hypothesis', hypothesis.__version__, '+ mutmut + pytest', pytest.__version__)"; \
    cd /tmp/rmp-smoke; \
    # Source-based coverage, end to end. The run must leave a .profraw, the
    # merge must read it, and the report must find coverage.c's mapping in it.
    check cov-build    clang -fprofile-instr-generate -fcoverage-mapping coverage.c -o coverage; \
    check cov-run      env LLVM_PROFILE_FILE=/tmp/rmp-smoke/coverage.profraw ./coverage; \
    check cov-merge    llvm-profdata merge -sparse coverage.profraw -o coverage.profdata; \
    expect cov-report  "coverage.c" llvm-cov report ./coverage -instr-profile=coverage.profdata; \
    # cppcheck analyses, it does not just parse: a known out-of-bounds write is
    # exit 1, and clean C++20 (designated initialisers, requires) is exit 0.
    refuse cppcheck-oob "arrayIndexOutOfBounds" \
        cppcheck -q --error-exitcode=1 --language=c++ --std=c++20 cppcheck_bad.cpp; \
    check cppcheck-ok  cppcheck -q --error-exitcode=1 --language=c++ --std=c++20 cppcheck_clean.cpp; \
    check san-build    clang++ -fsanitize=address,undefined -fno-sanitize-recover=all -g sanitize.cpp -o sanitize; \
    check fuzz-build   clang++ -fsanitize=fuzzer,address,undefined -g fuzz.cpp -o fuzz; \
    check mull-build   clang -fpass-plugin=/usr/lib/mull-ir-frontend-18 -g -grecord-command-line mull.c -o mull; \
    check tcc-build    tcc -gdwarf hello.c -o hello-tcc; \
    expect tcc-run     "hello 49" ./hello-tcc; \
    check mingw-build  x86_64-w64-mingw32-gcc-posix -O2 hello.c -o hello.exe; \
    if [ "$TARGETARCH" = "amd64" ]; then \
        expect wine-run "hello 49" env WINEDEBUG=-all WINEPREFIX=/tmp/rmp-smoke/wine wine64 ./hello.exe; \
        rm -rf /tmp/rmp-smoke/wine; \
    fi; \
    expect san-clean   "sum=4" ./sanitize; \
    refuse asan        "heap-buffer-overflow" ./sanitize heap; \
    refuse ubsan       "signed integer overflow" ./sanitize int; \
    refuse lsan        "detected memory leaks" ./sanitize leak; \
    # valgrind's memcheck on the same program built WITHOUT a sanitizer (the
    # two replace malloc, never one process): quiet on the clean run, and the
    # read past the block and the leak each stop it, with its exit status.
    check vg-build     g++ -g -O0 sanitize.cpp -o sanitize-plain; \
    expect valgrind    "ERROR SUMMARY: 0 errors" valgrind --leak-check=full \
        --errors-for-leak-kinds=definite,indirect --error-exitcode=99 ./sanitize-plain; \
    refuse vg-heap     "Invalid read of size 4" valgrind --error-exitcode=99 ./sanitize-plain heap; \
    refuse vg-leak     "definitely lost" valgrind --leak-check=full \
        --errors-for-leak-kinds=definite,indirect --error-exitcode=99 ./sanitize-plain leak; \
    expect libfuzzer   "Done 100 runs" ./fuzz -runs=100; \
    expect mull        "Mutation score: 75%" mull-runner-18 --allow-surviving ./mull; \
    # ESBMC, on C++20 with its own std::span: every index a caller can give is
    # right with the check, and without it there is one that is not, and it is
    # named. On 64 bits and on 32, where the framework's proofs run too.
    expect esbmc       "VERIFICATION SUCCESSFUL" esbmc prove.cpp --std c++20 --unwind 9; \
    refuse esbmc-oob   "span index out of bounds" esbmc prove.cpp --std c++20 --unwind 9 -D FAR; \
    # IKOS, on a reader that is right for a file of any size: it has to say so,
    # having asked something, and to find the read past the end of the same
    # reader with its check a step short.
    if [ "$TARGETARCH" = "amd64" ]; then \
        expect ikos      " safe" sh ikos.sh; \
        refuse ikos-oob  "an index past an end" sh ikos.sh -D FAR; \
        check  ikos-src  gzip -t /opt/ikos/share/doc/ikos-*.tar.gz /opt/ikos/share/doc/apron-*.tar.gz; \
        expect esbmc-32 "VERIFICATION SUCCESSFUL" esbmc prove.cpp --32 --idirafter /usr/include/x86_64-linux-gnu --std c++20 --unwind 9; \
        # A 32-bit C++ program with the sanitizers in it: it runs clean, says
        # how wide a pointer is, and is stopped on its mistake.
        check  m32-build clang++ -m32 -fsanitize=address,undefined -fno-sanitize-recover=all -g sanitize.cpp -o sanitize32; \
        expect m32-clean "sum=4" ./sanitize32; \
        refuse m32-asan  "heap-buffer-overflow" ./sanitize32 heap; \
        check  m32-elf   sh -c 'objdump -f ./sanitize32 | grep -q elf32-i386'; \
        check  m32-gcc   g++ -m32 -O0 sanitize.cpp -o sanitize32-gcc; \
        expect m32-plain "sum=4" ./sanitize32-gcc; \
    fi; \
    # Hypothesis under pytest, and mutmut, which forks a pytest per mutant. No
    # bytecode: pytest's assertion rewriting would otherwise leave 2 MB of .pyc
    # in this layer.
    cd /tmp/rmp-smoke/python; \
    export PYTHONDONTWRITEBYTECODE=1; \
    expect pytest      "2 passed" python3 -m pytest -q -p no:cacheprovider tests; \
    expect mutmut-run  "1 files mutated" mutmut run; \
    expect mutmut      "x_at_least__mutmut_1: killed" mutmut results --all true; \
    cd /work; \
    rm -rf /tmp/rmp-smoke; \
    if [ "$TARGETARCH" = "amd64" ]; then \
        check actionlint  actionlint --version; \
        check butler      butler -V; \
        check android-ndk test -d "$ANDROID_NDK_HOME"; \
        check android-sdk test -x "${ANDROID_HOME}/cmdline-tools/latest/bin/sdkmanager"; \
        expect gradle-home "warm_commit=${GRADLE_WARM_COMMIT}" cat "$GRADLE_USER_HOME/rmp-warm.properties"; \
    else \
        echo "  --  actionlint/butler/Android/Gradle home: amd64-only, absent on ${TARGETARCH} by design"; \
        if [ -e "$GRADLE_USER_HOME/rmp-warm.properties" ]; then \
            echo "SMOKE FAIL: ${TARGETARCH} carries a warmed Gradle home it cannot use" >&2; \
            exit 1; \
        fi; \
    fi; \
    echo "OK: image smoke check passed on ${TARGETARCH}"
