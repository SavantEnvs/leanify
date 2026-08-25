#!/usr/bin/env bash
#
# mayhem/build.sh — build the leanify fuzz harness + oracle.
#
# Runs inside the commit image (mayhem/Dockerfile) as `mayhem` in /mayhem. The base image
# (ghcr.io/savantenvs/base) exports the build contract — use these, don't redefine:
#   CC, CXX             stock clang / clang++
#   LIB_FUZZING_ENGINE  -fsanitize=fuzzer   (link into each harness that has a LLVMFuzzer entry)
#   SANITIZER_FLAGS     -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer
#   DEBUG_FLAGS         -g -gdwarf-3
#   SRC                 /mayhem (the repo source)
#
# leanify is a small, upstream-Makefile-only C++17 project. Its dependencies (LZMA,
# mozjpeg, pugixml, zopfli, zopflipng/lodepng) are all vendored source under lib/ — no
# system -dev packages, no network fetch, nothing to pre-fetch for the air-gapped rerun.
#
# This produces FOUR artifacts:
#   1. /mayhem/leanify_dispatch            — sanitized in-process libFuzzer target over
#                                             LeanifyFile() (mayhem/harness_leanify.cpp),
#                                             linked against the WHOLE library (leanify.cpp,
#                                             utils.cpp, formats/*.cpp + the vendored LZMA/
#                                             mozjpeg/pugixml/zopfli/zopflipng sources) all
#                                             compiled with -fsanitize=fuzzer-no-link so the
#                                             fuzzed code itself is instrumented, not just the
#                                             harness TU.
#   2. /mayhem/leanify_dispatch-standalone — same harness linked against $STANDALONE_FUZZ_MAIN
#                                             (one-shot reproducer, no libFuzzer runtime).
#   3. $SRC/leanify                        — the real CLI, built with upstream's OWN Makefile
#                                             (`make`), NORMAL (unsanitized) flags — the
#                                             honest functional oracle build. Built WITH
#                                             upstream's own -flto (Makefile default): that
#                                             matters because lib/LZMA/LzFind.c's unused
#                                             LzFindPrepare() references CPU_IsSupported_SSE41/
#                                             AVX2 from lib/LZMA/CpuArch.c, which upstream's
#                                             Makefile never compiles/links — LTO dead-code
#                                             elimination silently drops the never-called
#                                             function before that matters. Non-LTO builds
#                                             (steps 1 and 4 below) don't get that free pass,
#                                             so they compile CpuArch.c explicitly instead.
#   4. /mayhem/kat_probe                   — unsanitized known-answer probe
#                                             (mayhem/kat/kat_probe.cpp), linked against its
#                                             OWN independent unsanitized (non-LTO) object
#                                             build — deliberately not reusing step 3's -flto
#                                             objects, which a plain non-LTO link can't safely
#                                             consume.
set -euo pipefail

# clang rejects SOURCE_DATE_EPOCH='' (empty) — it must be unset or a valid integer.
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH

: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${CC:=clang}" ; : "${CXX:=clang++}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
: "${MAYHEM_JOBS:=$(nproc)}"
export SANITIZER_FLAGS DEBUG_FLAGS CC CXX LIB_FUZZING_ENGINE MAYHEM_JOBS

cd "$SRC"

WORK="$SRC/mayhem-build"
mkdir -p "$WORK/sanitized"

# -----------------------------------------------------------------------------------
# 1) Sanitized library objects: the library itself (leanify.cpp/utils.cpp/formats/*.cpp)
#    PLUS every vendored dependency it links against (LZMA, mozjpeg, pugixml, zopfli,
#    zopflipng/lodepng) — same source list as upstream's own Makefile (LEANIFY_OBJ +
#    LZMA_OBJ + MOZJPEG_OBJ + PUGIXML_OBJ + ZOPFLI_OBJ + ZOPFLIPNG_OBJ), minus main.o
#    (CLI arg parsing / taskflow — not linked into the harness) and fileio_linux.o (file
#    I/O — the harness never touches the filesystem). -fsanitize=fuzzer-no-link is
#    appended UNCONDITIONALLY (even when $SANITIZER_FLAGS is empty, i.e. the
#    no-sanitizer build) so every one of these TUs always carries SanCov instrumentation
#    — without this, only the harness TU would be covered and the actual format-parsing
#    code would record 0 edges under Mayhem.
# -----------------------------------------------------------------------------------
LIB_SRCS_CXX=(
  leanify.cpp utils.cpp
  formats/base64.cpp formats/bmp.cpp formats/data_uri.cpp formats/dwf.cpp formats/gft.cpp
  formats/gz.cpp formats/ico.cpp formats/jpeg.cpp formats/lua.cpp formats/mime.cpp
  formats/pe.cpp formats/png.cpp formats/rdb.cpp formats/swf.cpp formats/tar.cpp
  formats/vcf.cpp formats/xml.cpp formats/zip.cpp
  lib/pugixml/pugixml.cpp
  lib/zopflipng/lodepng/lodepng.cpp lib/zopflipng/lodepng/lodepng_util.cpp
  lib/zopflipng/zopflipng_lib.cc
)
LIB_SRCS_C=(
  lib/LZMA/Alloc.c lib/LZMA/CpuArch.c lib/LZMA/LzFind.c lib/LZMA/LzFindMt.c lib/LZMA/LzFindOpt.c
  lib/LZMA/LzmaDec.c lib/LZMA/LzmaEnc.c lib/LZMA/Threads.c
  lib/mozjpeg/jaricom.c lib/mozjpeg/jcapimin.c lib/mozjpeg/jcarith.c lib/mozjpeg/jcext.c
  lib/mozjpeg/jchuff.c lib/mozjpeg/jcmarker.c lib/mozjpeg/jcmaster.c lib/mozjpeg/jcomapi.c
  lib/mozjpeg/jcparam.c lib/mozjpeg/jcphuff.c lib/mozjpeg/jctrans.c lib/mozjpeg/jdapimin.c
  lib/mozjpeg/jdarith.c lib/mozjpeg/jdatadst.c lib/mozjpeg/jdatasrc.c lib/mozjpeg/jdcoefct.c
  lib/mozjpeg/jdhuff.c lib/mozjpeg/jdinput.c lib/mozjpeg/jdmarker.c lib/mozjpeg/jdphuff.c
  lib/mozjpeg/jdtrans.c lib/mozjpeg/jerror.c lib/mozjpeg/jmemmgr.c lib/mozjpeg/jmemnobs.c
  lib/mozjpeg/jsimd_none.c lib/mozjpeg/jutils.c
  lib/zopfli/hash.c lib/zopfli/squeeze.c lib/zopfli/gzip_container.c lib/zopfli/katajainen.c
  lib/zopfli/zopfli_lib.c lib/zopfli/cache.c lib/zopfli/zlib_container.c lib/zopfli/util.c
  lib/zopfli/tree.c lib/zopfli/deflate.c lib/zopfli/blocksplitter.c lib/zopfli/lz77.c
)

SANITIZED_OBJS=()
for src in "${LIB_SRCS_CXX[@]}"; do
  obj="$WORK/sanitized/${src//\//_}.o"
  "$CXX" -c -std=c++17 -fno-rtti -I"$SRC/lib" \
      $SANITIZER_FLAGS $DEBUG_FLAGS -fsanitize=fuzzer-no-link \
      "$SRC/$src" -o "$obj"
  SANITIZED_OBJS+=("$obj")
done
for src in "${LIB_SRCS_C[@]}"; do
  obj="$WORK/sanitized/${src//\//_}.o"
  "$CC" -c -I"$SRC/lib" \
      $SANITIZER_FLAGS $DEBUG_FLAGS -fsanitize=fuzzer-no-link \
      "$SRC/$src" -o "$obj"
  SANITIZED_OBJS+=("$obj")
done

# -----------------------------------------------------------------------------------
# 2) The libFuzzer harness (leanify_dispatch) — in-process, byte-buffer only, no file I/O.
# -----------------------------------------------------------------------------------
"$CXX" -std=c++17 -fno-rtti -I"$SRC" -I"$SRC/lib" \
    $SANITIZER_FLAGS $DEBUG_FLAGS -fsanitize=fuzzer-no-link $LIB_FUZZING_ENGINE \
    "$SRC/mayhem/harness_leanify.cpp" "${SANITIZED_OBJS[@]}" -lpthread -lm \
    -o /mayhem/leanify_dispatch

# -----------------------------------------------------------------------------------
# 3) Standalone (non-fuzzer) reproducer: same harness, LLVM's run-once driver instead
#    of the libFuzzer runtime. One input file, runs once, natural crash, no libFuzzer.
#    C++ harness: compile $STANDALONE_FUZZ_MAIN as C first so its LLVMFuzzerTestOneInput
#    reference keeps C linkage (clang++ would mangle it).
# -----------------------------------------------------------------------------------
"$CC" $SANITIZER_FLAGS $DEBUG_FLAGS -fsanitize=fuzzer-no-link \
    -c "$STANDALONE_FUZZ_MAIN" -o "$WORK/standalone_main.o"
"$CXX" -std=c++17 -fno-rtti -I"$SRC" -I"$SRC/lib" \
    $SANITIZER_FLAGS $DEBUG_FLAGS -fsanitize=fuzzer-no-link \
    "$SRC/mayhem/harness_leanify.cpp" "$WORK/standalone_main.o" "${SANITIZED_OBJS[@]}" -lpthread -lm \
    -o /mayhem/leanify_dispatch-standalone

# -----------------------------------------------------------------------------------
# 4) Oracle build: upstream's OWN Makefile, NORMAL (unsanitized) flags, building
#    in-place in $SRC (Makefile has no configurable OBJDIR) — a separate tree from the
#    sanitized build above ($WORK), so both coexist with no clean/stash dance. This is
#    what mayhem/test.sh's real CLI-shaped checks (if any) and the kat_probe link step
#    below both rely on.
# -----------------------------------------------------------------------------------
make -j"$MAYHEM_JOBS" CC="$CC" CXX="$CXX"

[ -x "$SRC/leanify" ] || { echo "oracle CLI binary ($SRC/leanify) missing after make" >&2; exit 1; }
file "$SRC/leanify" | grep -q 'dynamically linked' \
    || { echo "oracle CLI is not dynamically linked (regression guard tripped)" >&2; exit 1; }

# -----------------------------------------------------------------------------------
# 5) KAT probe (mayhem/kat/kat_probe.cpp): unsanitized, non-LTO objects of the SAME
#    library source list (leanify.cpp/utils.cpp/formats/*.cpp + vendored deps),
#    compiled independently of both the sanitized build (step 1: has ASan/UBSan/SanCov)
#    and the oracle `make` build (step 4: has -flto, which a plain non-LTO link can't
#    safely consume) — kat_probe calls LeanifyFile() directly, same as the fuzz
#    harness, and skips main.o (CLI arg parsing / taskflow) and fileio_linux.o (file
#    I/O), which it never needs.
# -----------------------------------------------------------------------------------
mkdir -p "$WORK/oracle_objs"
ORACLE_OBJS=()
for src in "${LIB_SRCS_CXX[@]}"; do
  obj="$WORK/oracle_objs/${src//\//_}.o"
  "$CXX" -c -std=c++17 -fno-rtti -O2 -I"$SRC/lib" "$SRC/$src" -o "$obj"
  ORACLE_OBJS+=("$obj")
done
for src in "${LIB_SRCS_C[@]}"; do
  obj="$WORK/oracle_objs/${src//\//_}.o"
  "$CC" -c -O2 -I"$SRC/lib" "$SRC/$src" -o "$obj"
  ORACLE_OBJS+=("$obj")
done

"$CXX" -std=c++17 -fno-rtti -O2 -I"$SRC" -I"$SRC/lib" \
    "$SRC/mayhem/kat/kat_probe.cpp" "${ORACLE_OBJS[@]}" -lpthread -lm \
    -o /mayhem/kat_probe

[ -x /mayhem/kat_probe ] || { echo "kat_probe missing after build" >&2; exit 1; }
file /mayhem/kat_probe | grep -q 'dynamically linked' \
    || { echo "kat_probe is not dynamically linked (regression guard tripped)" >&2; exit 1; }

echo "build.sh: OK — leanify_dispatch, leanify_dispatch-standalone, $SRC/leanify, kat_probe all built"
