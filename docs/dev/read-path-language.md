# Dashboard read-path language

The architecture decision record for the compiled `/api/state` and `/metrics` service
([#4766](https://github.com/p2pool-starter-stack/pithead/issues/4766)).

**Status: proposed. The owner decides.** Proposal: **Go**. No service code ships with this record.

## The question

Both replies are built in Python on the dashboard's event loop. The service that replaces that path
parses requests from the network and adds a second runtime to the dashboard image. The candidates
are C, C++, Rust and Go.

## Measured

[#4217](https://github.com/p2pool-starter-stack/pithead/issues/4217), 24 and 25 November 2026:
`GET /api/state?range=all&avg=10m`, about 283 KB of JSON, about 80,000 history rows, 100 rigs,
nothing cached. One arm64 macOS development machine under other load; run-to-run noise 0.98 to 1.06.

| Arm | CPU per request | Longest event-loop stall, 1 / 10 clients |
|---|---|---|
| Python as of 24 November | 97 ms | 123 / 1,225 ms |
| Python with four build-path fixes | 45 ms | 48 / 446 ms |
| Python with the fixes, a per-poll cache and an off-loop build | 39 ms, 0.3 ms cached | 21 / 41 ms |
| C function called from Python, columns kept by the poller | 23 ms | 29 / 236 ms |
| Go function, the same way | 28 ms | 42 / 302 ms |
| Separate Go process serving a reply Python builds on each poll | 1.8 ms, plus 38 ms of Python per poll | not recorded |

`/metrics` took 31 ms in Python, 12 ms with the Python fix and 3.6 ms with a compiled kernel.
All arms returned byte-identical bodies on 87 reference requests. The separate process dropped the
security headers and the session-cookie refresh. With the native module loaded, five test files
crashed the interpreter, for the C and the Go library alike.

After [#4605](https://github.com/p2pool-starter-stack/pithead/issues/4605) shipped byte-identical
Python fixes, #4766 records about 50 ms for a default `/api/state` at 100 rigs and 9.5 ms for
`/metrics`, on the same kind of machine.

## Not measured

- Rust and C++: no arm.
- A service that owns the whole read path, in any language.
- The Linux x86_64 image under load, and the 30-day, 10-pair cells #4217 asks for.
- Memory of a compiled service, image size and build time.

## Alternatives

| Language | Performance evidence | Memory safety on network input | Toolchain and supply chain in this repository |
|---|---|---|---|
| Go | Measured, within 5 ms of C per request | Memory-safe | `os/rootfs/Dockerfile` already builds two tools in a digest-pinned `golang` stage; the dashboard image would need the same stage. A static binary carries module versions that the image scan reads. |
| Rust | None | Memory-safe without a garbage collector | Nothing shipped here is built with Rust. The merge-mining test fixture has a digest-pinned `rust` stage; Dependabot watches its crates but ignores the compiler image. A shipped binary needs its own crate lock and audit gate, and a `cargo auditable` build for the scan to read crate versions. RigForge's Rust toolchain does not carry over by itself. |
| C | Measured, fastest by 5 ms | Not memory-safe | Smallest runtime, but an HTTP server, JSON and SQLite handling need libraries or hand-written parsers, with sanitizers and fuzzing as new gates. |
| C++ | None | Not memory-safe by default | As C, with a larger language surface to review. |

## Proposed decision

Go.

- C is the fastest measured arm, by 5 ms of CPU per request on a request Python answers from cache
  in 0.3 ms. That does not pay for unchecked memory in a process that parses requests.
- Rust is the other memory-safe choice. It has no measurement on this path and builds nothing shipped here.
- Go is measured and its compiler stage is already pinned in this repository.

The owner's direction of 24 November 2026 in #4217 was C for a small, simple component and Rust for anything large.
The 13 December rule in `AI_RULES.md` replaced it with a choice per feature, and this proposal departs from the earlier direction for the reasons above.

Nothing above shows that Go beats a cached Python arm. The default flips only on the benchmark in
[#4833](https://github.com/p2pool-starter-stack/pithead/issues/4833).

## What would reopen it

- The Go service misses #4766's latency, stall or CPU criteria on the Linux image while a
  prototype in another language meets them.
- The combined memory peak, mostly the Go runtime's share, does not fit the dashboard's limit.
