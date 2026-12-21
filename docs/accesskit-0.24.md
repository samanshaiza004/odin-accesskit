# AccessKit C 0.24.0 compatibility notes

Compared with the pinned 0.23.1 on 2026-12-21. The pin has **not** changed.

**Recommendation: no need to upgrade yet.** For the targets this binding
supports, 0.24.0 is source- and ABI-compatible at the header and export level
and adds no desktop API. Its desktop benefit is a few adapter fixes. Upgrade
when one of them is needed, or together with other work that needs a repin.

## What changed

Upstream marks 0.24.0 breaking because of its Rust dependency bump. The C
header gains iOS-family functions only.

| Area | 0.23.1 to 0.24.0 |
| --- | --- |
| Header declarations | Additions only, all for iOS, tvOS, visionOS and watchOS |
| Enums, structs, action payloads | No declaration changed |
| Exported `accesskit_*` symbols | Identical: Windows x64 448, macOS arm64/x64 454, Linux x64 444 |
| Windows DLL imports | Adds `api-ms-win-crt-heap-l1-1-0.dll`, part of the Universal CRT already required |
| macOS dylib | Same install name, dependencies and minimum OS (11.0 arm64, 10.12 x64) |
| Linux shared library | Same dependencies; still has **no SONAME** |

Adapter source changes that reach desktop users:

- macOS (0.27.1 to 0.27.3): the subclassing adapter tolerates a view that
  key-value observing has subclassed, and falls back to the original view's
  methods when its associated object is gone instead of panicking.
- Windows (0.35.1 to 0.35.3): `IsPassword` uses a consumer-library query
  instead of comparing the role directly.
- AT-SPI common (0.21.0 to 0.21.2): adapters are inserted in sorted order.
  This binding does not wrap the Linux adapter.

## What an upgrade would need

- New archive, header and per-file SHA-256 pins, and regenerated constants and
  coverage.
- No change to linkage or packaging. Linux shared linkage stays blocked on the
  missing SONAME.

## Not covered

- Nothing was linked or run against 0.24.0: the ABI contract, binding tests
  and native examples still have to pass before a repin.
- Static archives were not inspected, only the x64 and arm64 shared libraries.
- The whole-archive digest was not checked. The files compared were read
  individually from the release archive, and its header matches the 0.24.0 tag.
