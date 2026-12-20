#!/bin/sh
# SPDX-License-Identifier: CDDL-1.0
# In-tree developer build. No kernel module, registration or installation.
set -eu
cd "$(dirname "$0")/.."
if [ "$(uname -s)" != Darwin ] || [ "$(id -u)" -eq 0 ]; then
    echo "Run on macOS as an ordinary user" >&2
    exit 1
fi
SDKROOT=$(xcrun --sdk macosx --show-sdk-path)
gettext=$(brew --prefix gettext)
openssl=$(brew --prefix openssl@3)
PATH="$(brew --prefix libtool)/libexec/gnubin:$(brew --prefix coreutils)/libexec/gnubin:$(brew --prefix gnu-sed)/libexec/gnubin:$PATH"
export SDKROOT PATH
./autogen.sh
./configure --enable-fskit --with-config=user --disable-pyzfs \
    --disable-shared --enable-static \
    CPPFLAGS="-I$gettext/include -I$openssl/include" \
    LDFLAGS="-L$gettext/lib -L$openssl/lib"
make gitrev
make -j"$(sysctl -n hw.ncpu)" fskit-lab
