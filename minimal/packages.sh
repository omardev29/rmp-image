#!/bin/sh
# What a game needs to be written, built and played, and nothing else.
set -eu

# The LLVM that Alpine's Mesa draws with, so that there is one LLVM for both. It is Alpine's default
# too, whose clang and clangd have no number in their name.
llvm=23

# !pyc: Python's library without its compiled copy.
apk add --no-cache \
    "clang$llvm" "clang$llvm-extra-tools" mold cmake samurai python3 '!pyc' \
    bash curl git neovim ripgrep fd xclip wl-clipboard \
    libx11-dev libxcursor-dev libxi-dev libxinerama-dev libxrandr-dev libxxf86vm-dev libdrm-dev \
    wayland-dev wayland-protocols libxkbcommon-dev \
    mesa-gl mesa-egl mesa-dri-gallium libpulse

# only PACKAGE FILE...: those files of a package, without the rest of it.
only() {
    package=$1
    shift
    apk fetch --no-cache --quiet --stdout "$package" | tar -xz -C / "$@"
}

# mesa-dev brings OpenCL with it, llvm all of LLVM's tools, and tree-sitter-cli Node.
bin=usr/lib/llvm$llvm/bin
only mesa-dev usr/include usr/lib/libGL.so usr/lib/libEGL.so usr/lib/pkgconfig
only "llvm$llvm" $bin/llvm-ar $bin/llvm-ranlib $bin/llvm-nm $bin/llvm-objcopy $bin/llvm-strip \
    $bin/llvm-symbolizer
only tree-sitter-cli usr/bin/tree-sitter

# The names a build asks for. clang links with mold, and takes from gcc the library it calls gcc_s.
for tool in ar ranlib nm objcopy strip; do
    ln -s "/$bin/llvm-$tool" "/usr/local/bin/llvm-$tool"
    ln -s "/$bin/llvm-$tool" "/usr/local/bin/$tool"
done
ln -s "/$bin/llvm-symbolizer" /usr/local/bin/llvm-symbolizer
ln -s /usr/bin/clang /usr/local/bin/cc
ln -s /usr/bin/clang++ /usr/local/bin/c++
ln -s /usr/bin/mold /usr/local/bin/ld
ln -s libgcc_s.so.1 /usr/lib/libgcc_s.so

# The game's folder comes from outside, and may belong to another user.
git config --system --add safe.directory '*'
