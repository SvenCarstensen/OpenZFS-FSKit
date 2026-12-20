#!/bin/sh
# SPDX-License-Identifier: CDDL-1.0
set -eu
script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
exec python3 "$script_dir/fskit-package.py" "$@"
