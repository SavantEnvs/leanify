// mayhem/harness_leanify.cpp — libFuzzer harness for Leanify's top-level format
// dispatcher, LeanifyFile() (declared in leanify.h, defined in leanify.cpp).
//
// LeanifyFile(void* file_pointer, size_t file_size, size_t size_leanified, filename)
// takes an in-memory byte buffer + size and does NO file I/O itself: it calls
// GetType() to sniff the buffer (magic bytes for PNG/JPEG/ZIP/GZ/ICO/PE/SWF/LUA/RDB/GFT/
// DWF, a checksum probe for TAR, a parse attempt for XML/SVG/FB2, plus a filename-
// extension hint for HTML/JS/CSS/VCF/MIME) and dispatches to the matching per-format
// Leanify() implementation under formats/. That makes this single dispatcher entry
// point a strong fuzz target across the whole formats/ surface — no thin per-format
// wrapper needed.
#include <cstddef>
#include <cstdint>
#include <vector>

#include "leanify.h"

// Every formats/*.{h,cpp} translation unit declares these `extern`; upstream's own
// main.cpp supplies the one definition via main.h (see main.h / main.cpp). This harness
// does NOT link main.o (it has its own CLI-arg parsing / taskflow / file-I/O baggage we
// don't want in a byte-buffer-only fuzz target), so it provides the single definition
// instead.
bool is_fast = false;                     // exercise the real recompression code paths
                                           // (zopfli/zopflipng/mozjpeg), not just the
                                           // fast/no-op branches, for maximum coverage
bool is_verbose = false;                  // keep stdout/stderr quiet & fast under fuzzing
int iterations = 1;                       // zopfli/zopflipng iteration count: 1 keeps
                                           // per-input cost low so fuzzing throughput stays
                                           // high while still exercising the real codec path
bool zopflipng_lossy_transparent = true;
int depth = 1;
// Bound zip-in-zip / tar-in-tar / pe-in-pe / xml(fb2)-in-... recursive re-dispatch
// (formats/*.cpp increment `depth` before recursing into LeanifyFile on nested content,
// checked against max_depth before each recursive step) so a crafted deeply-nested
// container can't turn one input into unbounded recursive work. 8 is far more nesting
// than any real-world fixture needs.
int max_depth = 8;

extern "C" int LLVMFuzzerTestOneInput(const uint8_t* data, size_t size) {
  if (size == 0)
    return 0;

  // LeanifyFile mutates its buffer in place (formats shrink/shift bytes toward the
  // front; output is never larger than the input) and never reads/writes past
  // [file_pointer, file_pointer + file_size), so a plain heap copy is enough for ASan to
  // catch any out-of-bounds access precisely. Reset the per-call globals formats mutate
  // (depth) each time — libFuzzer reuses this process across many thousands of inputs.
  std::vector<uint8_t> buf(data, data + size);
  depth = 1;
  LeanifyFile(buf.data(), buf.size());
  return 0;
}
