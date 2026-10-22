# source packaging/env_mm.sh  – aktiviert die micromamba-Toolchain für den Linux-Build (ohne sudo/apt)
export MM_ENV="$HOME/development/mm/root/envs/fluttertools"
export PATH="$MM_ENV/bin:$HOME/development/flutter/bin:$PATH"
export PKG_CONFIG_PATH="$MM_ENV/lib/pkgconfig:$MM_ENV/share/pkgconfig"
export CC="$MM_ENV/bin/clang" CXX="$MM_ENV/bin/clang++"
