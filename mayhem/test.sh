#!/usr/bin/env bash
#
# mayhem/test.sh — RUN leanify's functional oracle (already built by mayhem/build.sh).
# exit 0 = pass.
#
# leanify ships NO upstream test suite (verified: no tests/ dir, no CI test target —
# .github/workflows/*.yml only runs `make` across OS/compiler combinations; there is no
# fixture, no assertion, nothing beyond "does it compile"). So this is a self-authored
# KNOWN-ANSWER oracle (the second option in the porting brief's §4): mayhem/kat/kat_probe
# (built by build.sh, unsanitized, linked against the exact objects `make` produced for
# the real CLI) runs LeanifyFile() — the same dispatcher entry point the fuzz harness
# calls — against THREE fixed fixtures under mayhem/kat/ and asserts EXACT byte-for-byte
# output against a golden file, also committed under mayhem/kat/ (see kat_probe.cpp for
# what each of the three exercises: SVG default-attribute stripping, GZ fast-mode header
# stripping, and a TAR archive recursing into a contained SVG member).
#
# This oracle is behavioral per SPEC §6.3: a program neutered to exit(0) immediately
# never reaches kat_probe's comparisons (or never gets invoked at all, since the neuter
# shim _exit(0)s every non-system executable), so the sabotage check fails it correctly.
#
# Do NOT build here — mayhem/build.sh already compiled kat_probe (with the project's
# normal, unsanitized flags). This script only RUNS it and reports counts. If it's
# missing, that's a build.sh bug — fail loudly rather than silently rebuilding.
set -uo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
cd "$SRC"

# emit_ctrf <tool> <passed> <failed> [skipped] [pending] [other]
emit_ctrf() {
  local tool="$1" passed="$2" failed="$3" skipped="${4:-0}" pending="${5:-0}" other="${6:-0}"
  local tests=$(( passed + failed + skipped + pending + other ))
  cat > "${CTRF_REPORT:-$SRC/ctrf-report.json}" <<JSON
{
  "results": {
    "tool": { "name": "$tool" },
    "summary": {
      "tests": $tests,
      "passed": $passed,
      "failed": $failed,
      "pending": $pending,
      "skipped": $skipped,
      "other": $other
    }
  }
}
JSON
  printf 'CTRF {"results":{"tool":{"name":"%s"},"summary":{"tests":%d,"passed":%d,"failed":%d,"pending":%d,"skipped":%d,"other":%d}}}\n' \
    "$tool" "$tests" "$passed" "$failed" "$pending" "$skipped" "$other"
  [ "$failed" -eq 0 ]
}

if [ ! -x /mayhem/kat_probe ]; then
  echo "test.sh: /mayhem/kat_probe missing — build.sh should have produced it" >&2
  emit_ctrf "leanify-kat" 0 3
  exit 1
fi

KAT_OUT="$(/mayhem/kat_probe "$SRC/mayhem/kat" 2>&1)"
KAT_RC=$?
echo "$KAT_OUT"

kat_pass=$(printf '%s\n' "$KAT_OUT" | grep -c '^KAT [0-9](.*): PASS' || true)
kat_fail=$(printf '%s\n' "$KAT_OUT" | grep -c '^KAT [0-9](.*): FAIL' || true)
PASSED=$kat_pass
FAILED=$kat_fail

# kat_probe always emits exactly 3 "KAT N(...): PASS|FAIL" lines on a normal run (one
# per known-answer fixture) — if fewer than 3 total lines appeared (crash, or the
# neuter shim's _exit(0) firing before any check runs), unconditionally count the
# missing ones as failures rather than silently skipping them.
kat_total=$((kat_pass + kat_fail))
if [ "$kat_total" -lt 3 ]; then
  missing=$((3 - kat_total))
  echo "test.sh: kat_probe (exit $KAT_RC) only reported $kat_total/3 known-answer checks" >&2
  FAILED=$((FAILED + missing))
fi

emit_ctrf "leanify-kat" "$PASSED" "$FAILED"
