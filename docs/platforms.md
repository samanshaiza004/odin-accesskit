# Platforms and validation

| Target | Contract |
| --- | --- |
| Windows x64 / MSVC | Core binding, native HWND subclassing adapter, C ABI and native example checks |
| macOS arm64 / x64 | Core binding, NSWindow subclassing adapter, C ABI and native example checks |
| Linux x64 | Core binding and C ABI; native AT-SPI adapter is not wrapped |
| Other targets | Untested; no support promise |

CI checks the actual C compiler/Odin aggregate argument and return ABI for
Rect and TextSelection, not just struct sizes. The native adapter examples
are small integration fixtures. Their smoke exits do not prove real
Narrator/NVDA/VoiceOver behavior. The binding was previously exercised through
Alicorn on Windows and macOS; that evidence applies to Alicorn's host, not
every external consumer. Test a new host with the relevant screen reader.

Create the Windows adapter on the HWND-owning thread before the window is
shown/focused. Update, focus-state notification and destruction belong on
that thread. On macOS, create a valid NSWindow and content view on the main
thread, then attach the adapter before showing the window. Keep the native
window alive until adapter destruction. AccessKit uses top-left/y-down
coordinates; the host must follow its adapter coordinate contract and keep
bounds consistent when display scale changes.

## Scrolling

`node_set_scroll_x`, `node_set_scroll_y` and their minimum and maximum store
values on the node, but the Windows, macOS and Linux adapters in AccessKit C
0.23.1 (and 0.24.0) never read them. In particular, Windows has no UI
Automation Scroll pattern. Setting them is correct and costs little, but a
desktop screen reader will not report scroll position because of it.

The scroll request those adapters do send is `ACTION_SCROLL_INTO_VIEW`, for
nodes that advertise it. Text ranges may add a scroll hint. The Linux adapter
can also send `ACTION_SCROLL_TO_POINT`. Handle these first.

## Native lifetimes

macOS `macos_add_focus_forwarder_to_window_class` installs permanent methods
on an NSWindow subclass. AccessKit must remain loaded for the process lifetime.
Static linkage provides that lifetime, as does linking the shared dylib at
build time with `ACCESSKIT_SHARED`; do not load it with `dlopen` and unload it. Native adapters own
neither your windows nor application state. Inactive adapters can return nil
event queues; non-nil queues must be raised exactly once.

The bootstrap retrieves matching libraries and headers from AccessKit C
0.23.1, verifies SHA-256, and needs no Rust installation. Source builds are
possible using [upstream's instructions](https://github.com/AccessKit/accesskit-c/tree/0.23.1);
keep the same version, target architecture and linkage contract.

Static linkage is the default on every target. Windows and macOS can link the
release's shared library with `-define:ACCESSKIT_SHARED=true`; see the
[README](../README.md#shared-linkage). The shared Windows build loads
`accesskit.dll` from beside the executable, and the macOS build loads
`@rpath/libaccesskit.dylib`. Linux x64 rejects the define at compile time.
