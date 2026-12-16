#!/bin/sh
# Builds native/ops with a harness and runs it: first the checks under
# sanitizers, then the timings at -O3.
#
#   tool/ops_harness/run.sh            checks, then timings on 4000x3000
#   tool/ops_harness/run.sh 6000 4000  timings on another size
#
# The checks run under UBSan and a memory checker: AddressSanitizer, or on
# macOS Guard Malloc, because the AddressSanitizer of Apple clang 17 hangs at
# start-up on macOS 26. UBSan's alignment check is off: the vendored resizer
# stores ints at unaligned addresses in its SIMD paths, which every target we
# build for allows.
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
out=${TMPDIR:-/tmp}/imagekit_ops_harness
mkdir -p "$out"
cc=${CC:-cc}
src="$root/tool/ops_harness/ops_harness.c $root/native/ops/ik_ops.c
  $root/native/ops/ik_orientation.c"
ubsan="-fsanitize=undefined -fno-sanitize=alignment -fno-sanitize-recover=undefined"
common="-std=c11 -D_POSIX_C_SOURCE=200809L -ffp-contract=off -I $root/native"

if [ "$(uname -s)" = Darwin ]; then
  # shellcheck disable=SC2086
  $cc $common -g -O1 $ubsan -Wall -Wextra $src -lm -o "$out/check"
  # Every allocation ends at an unmapped page, then starts at one.
  DYLD_INSERT_LIBRARIES=/usr/lib/libgmalloc.dylib MALLOC_STRICT_SIZE=1 \
    "$out/check"
  DYLD_INSERT_LIBRARIES=/usr/lib/libgmalloc.dylib MALLOC_PROTECT_BEFORE=1 \
    "$out/check"
else
  # shellcheck disable=SC2086
  $cc $common -g -O1 -fsanitize=address $ubsan -Wall -Wextra $src -lm \
    -o "$out/check"
  "$out/check"
fi

# shellcheck disable=SC2086
$cc $common -O3 -DNDEBUG $src -lm -o "$out/bench"
"$out/bench" bench "${1:-4000}" "${2:-3000}"
