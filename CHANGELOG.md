# Changelog

## Unreleased

## 0.2.0 — 2026-12-21

Source-compatible with 0.1.0. AccessKit C stays at 0.23.1.

- Add opt-in shared linkage. `-define:ACCESSKIT_SHARED=true` imports
  `libaccesskit.dylib` on macOS; on Windows the shared directory's
  `accesskit.lib` import library selects `accesskit.dll`. Static linkage
  stays the default, and Linux rejects the define at compile time.
- `bootstrap.sh --shared [--library-directory | --runtime-library]` and
  `bootstrap.ps1 -Linkage Shared` extract and verify the shared release files.
- Checks run the binding tests, external consumer and native smoke with both
  linkages on Windows and macOS, and require shared builds to fail to start
  until the shared library is beside them or on their rpath.
- `check.ps1` uses the first `odin` on PATH when several are installed.
- Fix `action_request_copy` leaving the borrowed C text pointer in a failed
  snapshot's payload. A failed copy now returns an empty snapshot that is safe
  to destroy; a failing-allocator test covers it.
- `verify-uia.ps1` selects the example's window by process and window class
  instead of the process's first top-level window, which could be a console
  or IME window. On timeout it lists the process's windows. `check.ps1` runs
  it three times per linkage (`-UiaRuns`).
- Add typed action payload accessors, `action_request_custom_action`,
  `_text_value`, `_numeric_value`, `_scroll_unit`, `_scroll_hint`,
  `_scroll_target`, `_scroll_offset` and `_text_selection`. They take a
  borrowed view or an owned snapshot, check the payload tag and do not
  allocate. `Action_Data_ABI` is unchanged.
- Add get, set and clear procedures for `scroll_x`, `scroll_y` and their
  minimum and maximum. The desktop adapters do not expose these yet; see
  `docs/platforms.md`.
- Record an AccessKit C 0.24.0 comparison in `docs/accesskit-0.24.md`. The pin
  stays at 0.23.1.
- Verify selected cached AccessKit libraries, header and notices against
  per-file SHA-256 pins on every bootstrap; atomically repair corrupted files
  from the retained verified archive and test repair on each CI target.
- Bootstrap expands only the host library, header and notices, which makes the
  consumer cache smaller.

Known issue, also in 0.1.0: `windows_subclassing_adapter_update_focus_state`
calls a function that AccessKit C 0.23.1 does not provide, so a program that
uses it fails to link. The subclassing adapter needs no such call.

## 0.1.0 — 2026-10-30

- Extract the independent Odin binding and C ABI contracts from Alicorn.
- Preserve AccessKit C 0.23.1; verify binary/header downloads with SHA-256.
- Keep typed owning handles, safe action snapshots and native Windows/macOS adapters.
- Provide independent core consumer and native examples, external-import checks,
  aggregate ABI round trips and Windows/macOS/Linux core CI.
- Add every named role/action/byte enum from the pinned C header, generated
  coverage assertions, and an explicit manifest of remaining raw C functions.
- Fix NumericValue union decoding to reinterpret the f64 bits. A C-created
  regression covers every supported tagged action payload.
- Confirm tree-info ownership against upstream and test metadata after transfer.
- Document ownership, callbacks, Unicode indices, platform lifetimes and limits.
