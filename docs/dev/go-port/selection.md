# Per-piece implementation selection (#4214)

The generated `pithead` is the installed entry point. At startup it decides, per
verb, whether the Go launcher or the Bash reference implementation runs. Every
piece of the Go port (pithead#3811) flips to Go in its own release through this
table, so a release never flips a whole binary at once.

## The table

The piece, its default, and the release that flipped it, in this order:

| piece | default | flipped in |
| --- | --- | --- |
| `help` | `bash` | - |
| `status` | `bash` | - |
| `payout-keys` | `bash` | - |
| `config-document` | `bash` | - |
| `caddy-render` | `bash` | - |
| `env-render` | `bash` | - |
| `doctor` | `bash` | - |

A tier-1 test fails when this table and
`_pithead_impl_table` in `lib/pithead/00a-impl-launcher.sh` disagree. Flipping
a piece means changing its row here and its default in the table together.

## The verb-to-piece map

Only these top-level verbs have an owning piece. A verb with no piece always
runs the Bash reference implementation. Each row is one verb and its piece:

- `help` -> `help`
- `-h` -> `help`
- `--help` -> `help`
- `version` -> `help`
- `-V` -> `help`
- `--version` -> `help`
- `status` -> `status`
- `doctor` -> `doctor`

A piece without any top-level verb —
`payout-keys`, `config-document`, `caddy-render`, `env-render` — is selected
by the Bash implementation itself with `_pithead_impl_selected <piece>` when it
reaches that layer.

A tier-1 test fails when this map and `_pithead_impl_verb_map` in
`lib/pithead/00a-impl-launcher.sh` disagree.

## Choosing a mode

The mode for a verb resolves in this order:

1. `PITHEAD_IMPL` from the environment.
1. A persistent selection file: `/etc/pithead-impl`, or `PITHEAD_IMPL_FILE`
   where set. The file must hold exactly one `PITHEAD_IMPL=<selection>` line.
1. The table default.

`PITHEAD_IMPL` holds a comma-separated list of piece names, or `bash`. An
explicit list selects Go for exactly the listed pieces and Bash for everything
else; `bash` forces Bash for all pieces. An unknown piece name fails loudly and
runs nothing — including the old whole-binary value `go`, which is not a piece
name. A selection file that is a symlink, owned by neither root nor the
invoking user, writable beyond its owner, unreadable, or malformed fails
loudly the same way.

Timers, path units, and `sudo` drop the environment, so they resolve through
the persistent file and the table default. An operator pinning units without
the file can instead drop in `Environment=PITHEAD_IMPL=bash` on the pithead
units.

## Go-side contract

When a verb resolves to Go, the launcher execs `$PITHEAD_GO_BINARY` when set,
otherwise `go/bin/pithead` beside the entry point, with the same argv, streams,
and descriptors, and exports `PITHEAD_GO_REFERENCE` as the fixed entry-point
path (`PITHEAD_SELF`).

- A missing or not-regular-file Go binary is not an error: the launcher
  continues with the Bash reference implementation, same argv, streams, and
  exit status. Neither is a Go binary `exec` cannot start (bad interpreter,
  wrong architecture): the launcher clears `PITHEAD_GO_REFERENCE` and
  `PITHEAD_IMPL_LAUNCHED` again and continues in Bash.
- Before execing the Go side the launcher exports `PITHEAD_IMPL_LAUNCHED=1`,
  and a launcher that already sees it never execs Go again, so a hand-back
  that forgets `PITHEAD_IMPL=bash` cannot loop.
- For any argv the Go side does not own, it must `exec bash` with
  `PITHEAD_GO_REFERENCE` (the fixed entry-point path), the original argv, the
  original streams and descriptors, and `PITHEAD_IMPL=bash` in the environment.
  `bash` forces Bash for every piece, so the re-entered launcher runs in place
  and the handoff cannot recurse.
- A Go-side failure of a verb it owns is that verb's failure; the launcher does
  not replay it in Bash.

## The payout-keys piece (#4220)

Every config path (setup, apply, the appliance wizard spool and the dashboard
control runner) validates payout addresses through the same three functions:

- Monero: `monero_address_type` classifies a Monero mainnet address as `primary`,
  `integrated`, `subaddress`, `checksum` or `invalid`. P2Pool can pay only a
  primary address. After the prefix and length gate it decodes block-wise
  base58 and checks the network byte and the four-byte checksum, which uses
  legacy Keccak-256 rather than SHA3. Without a working `python3` the shape
  verdict stands alone.
- Tari: `tari_address_type` answers `ok`, `checksum`, `network`, `invalid` or
  `unchecked`. It accepts base58 and emoji forms, single or dual, with an
  optional payment id (RFC-0155), and checks length, the one-byte DammSum
  checksum, the network byte and the feature bits in the order Tari's own
  parser does. Without `python3` the verdict is `unchecked`.
- View keys: `payout_public_view_key` derives a public view key from a canonical private
  scalar, not an Ed25519 seed, and fails closed when it cannot validate. The
  arithmetic is variable-time, so it is for validation only and never for
  signing.

All three consult `_pithead_impl_selected payout-keys` at their own layer. When the
piece is selected the Bash slice runs the same `go/bin/pithead` binary as a
helper, found through `PITHEAD_GO_BINARY`, then `SCRIPT_DIR`, then the stack
file's own directory so that sourced suites select too. The slice exports
`PITHEAD_IMPL_LAUNCHED=1` on that call — the same marker the launcher exports
before execing the Go side — and the binary answers helper mode only with both
markers set. The launcher unsets `PITHEAD_GO_HELPER` before it execs the Go
side, so a stray one in a shell cannot turn an ordinary invocation into a
silent helper. `PITHEAD_GO_HELPER`
names the helper: `payout-keys-address` classifies one address,
`payout-keys-derive` derives a public view key. A request and its answer are
NUL-terminated fields on stdin and stdout; a private view key travels only
over stdin, never in argv or the environment. The helper exits 0 only when
the full request succeeded.

Any anomaly — missing or unstartable binary, a failing python3, an address or
key over 4096 characters (the reference passes it to `python3` as an argument,
which the kernel bounds), a nonzero helper exit, extra or unterminated fields, an answer outside the expected
shape — falls back to the Bash reference implementation for that call, which
is also what answers when the piece is not selected. The Go side may therefore
never disagree with Bash byte for byte, and the degraded answers (shape-only
classification, `unchecked`, no python3) must come from the same fallback
whichever implementation was reached.

For its own argv the binary follows the Go-side contract above, so executing
it directly hands every verb back to the reference. That handoff sets
`PITHEAD_IMPL=bash`, so while a verb piece such as `doctor` is still unported,
selecting it together with `payout-keys` runs that verb's address checks in
Bash.
`tests/stack/standalone/test_go_payout_keys_parity.sh` compares the two
implementations byte for byte on a fixture table, on the helper protocol, and
on every fallback path; `make test-go-payout-keys-parity` runs it, and
`make test-go` runs the Go unit tests beside it.

The default for `payout-keys` stays `bash`. A selected call still starts
`python3` once, to check that the reference could answer in full, and then
starts the Go binary, so it is slower than the reference.

## Testing both modes

`tests/stack/lib.sh` scrubs the operator's `PITHEAD_*` variables (see the
[testing guide](../testing-guide.md#commands) for the two it keeps), then
exports `PITHEAD_IMPL` from `PITHEAD_TEST_IMPL` when that is set, so the
existing suites run unchanged under a selection. Under `PITHEAD_TEST_IMPL` it
also points `PITHEAD_GO_BINARY` at a built `go/bin/pithead`, because the
suites' sandboxes copy the CLI alone. The Shell workflow's `shell-block`
matrix runs every `run.sh` block twice: once with no selection (the table
default) and once with `PITHEAD_TEST_IMPL` listing every piece. Every
`pithead` call the suites make in that leg passes through the selection, and
both the fallback path and the Go side's handoff back to Bash must keep the
assertions of the default leg; the fallback contract itself is asserted per
verb in `tests/stack/standalone/test_impl_launcher.sh`. Both Shell jobs build
`go/bin/pithead` (`make go-build`), so a selected leg runs the Go helpers
rather than only their fallback path.
