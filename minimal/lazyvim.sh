#!/bin/sh
# LazyVim, ready for its first start: the plugins at the commits of lazy-lock.json, the parsers of
# lua/config/languages.lua, and clangd, which is Alpine's (lua/plugins/clangd.lua).
set -eu

nvim --headless '+Lazy! restore' '+lua require("config.languages").wait()' +qa
rm -rf "$HOME/.cache" /tmp/nvim.*

# Whoever the container runs as (docker run --user) opens it as its own.
chmod -R a+rwX "$HOME"
