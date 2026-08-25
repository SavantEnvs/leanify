////////////////////////////////////////////////////////////////////////////
// mayhem/kat/kat_probe.cpp — known-answer test for Leanify's LeanifyFile()
// dispatcher.
//
// Leanify ships NO upstream test suite at all (verified: no tests/, no CI test
// target — .github/workflows/*.yml only runs `make` across OS/compiler combos). So
// this is a self-authored KNOWN-ANSWER oracle (the second option in the porting
// brief's §4), built from THREE unconditional assertions against fixed inputs ->
// exact expected byte-for-byte output, captured from a real run of this exact code
// (not invented):
//
//   1. mayhem/kat/svg_in.svg -> svg_expected.svg: an SVG document with default
//      attribute values (width="100%", height="100%", fill="#000", x="0", y="0")
//      that formats/xml.cpp's SVG branch removes deterministically (no compression
//      heuristics involved at all — pugixml parse + a fixed rule table).
//   2. mayhem/kat/gz_in.gz -> gz_expected.gz: a GZIP stream with FNAME set, run
//      through the fast-mode (is_fast=true) header-stripping path in formats/gz.cpp
//      — deterministic byte moves, no zopfli recompression involved.
//   3. mayhem/kat/tar_in.tar -> tar_expected.tar: a TAR archive containing one SVG
//      member (a *different* SVG than case 1, using a <g> wrapper). This exercises
//      formats/tar.cpp's checksum-verify + recursive LeanifyFile() dispatch into the
//      contained member (formats/tar.cpp -> formats/xml.cpp) together with the
//      `depth` recursion-bound plumbing this harness/probe also relies on.
//
// All three call LeanifyFile() directly (the exact same entry point mayhem's fuzz
// harness calls) rather than shelling out to the CLI, so the check is a direct,
// unconditional assertion on the library's real behavior. A build that neuters the
// program (e.g. an early exit(0)) never reaches these comparisons, so this oracle is
// behavioral per SPEC §6.3: it fails on a sabotaged program, not just a crashing one.
//
// Exits 0 iff ALL THREE known-answer checks pass exactly; exits 1 and prints a
// diagnostic otherwise. Built with the project's NORMAL (unsanitized) flags as part
// of the oracle build (mayhem/build.sh links it against the exact same objects
// upstream's own `make` produces for the CLI).
////////////////////////////////////////////////////////////////////////////

#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#include "leanify.h"

// The globals every formats/*.{h,cpp} translation unit declares `extern` (normally
// defined once by upstream's own main.cpp via main.h). This probe links WITHOUT
// main.o, so it supplies the one definition instead — see mayhem/harness_leanify.cpp
// for the identical arrangement on the fuzz-target side.
bool is_fast = true;   // deterministic GZ header-strip path (skip zopfli recompression);
                        // has no effect on the XML/TAR checks (they never consult it)
bool is_verbose = false;
int iterations = 1;
bool zopflipng_lossy_transparent = true;
int depth = 1;
int max_depth = 8;

namespace {

bool ReadFile(const std::string& path, std::vector<uint8_t>* out) {
  FILE* f = fopen(path.c_str(), "rb");
  if (!f) {
    fprintf(stderr, "kat_probe: cannot open %s: %s\n", path.c_str(), strerror(errno));
    return false;
  }
  fseek(f, 0, SEEK_END);
  long sz = ftell(f);
  fseek(f, 0, SEEK_SET);
  if (sz < 0) {
    fclose(f);
    return false;
  }
  out->resize(static_cast<size_t>(sz));
  size_t got = sz ? fread(out->data(), 1, static_cast<size_t>(sz), f) : 0;
  fclose(f);
  if (got != static_cast<size_t>(sz)) {
    fprintf(stderr, "kat_probe: short read on %s\n", path.c_str());
    return false;
  }
  return true;
}

// Runs LeanifyFile() on <dir>/<name>_in.<ext> and asserts the result is byte-for-byte
// identical to <dir>/<name>_expected.<ext>. Returns true iff the check passes.
bool RunCase(const char* label, const std::string& dir, const std::string& stem, const std::string& ext) {
  std::vector<uint8_t> in, expected;
  const std::string in_path = dir + "/" + stem + "_in." + ext;
  const std::string expected_path = dir + "/" + stem + "_expected." + ext;

  if (!ReadFile(in_path, &in) || !ReadFile(expected_path, &expected)) {
    fprintf(stderr, "KAT %s: FAIL (fixture missing/unreadable)\n", label);
    return false;
  }

  size_t orig_size = in.size();
  depth = 1;
  size_t new_size = LeanifyFile(in.data(), in.size(), 0, in_path);

  bool pass = (new_size == expected.size()) && (memcmp(in.data(), expected.data(), new_size) == 0);
  if (pass) {
    fprintf(stderr, "KAT %s: PASS (%zu -> %zu bytes, exact match)\n", label, orig_size, new_size);
  } else {
    fprintf(stderr, "KAT %s: FAIL (got %zu bytes, want %zu bytes, or content mismatch)\n", label, new_size,
            expected.size());
  }
  return pass;
}

}  // namespace

int main(int argc, char** argv) {
  if (argc != 2) {
    fprintf(stderr, "usage: %s <kat-fixture-dir>\n", argv[0]);
    return 1;
  }
  const std::string dir = argv[1];

  bool ok = true;
  ok &= RunCase("1(svg)", dir, "svg", "svg");
  ok &= RunCase("2(gz)", dir, "gz", "gz");
  ok &= RunCase("3(tar)", dir, "tar", "tar");

  return ok ? 0 : 1;
}
