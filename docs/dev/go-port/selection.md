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

## Testing both modes

`tests/stack/lib.sh` scrubs the operator's `PITHEAD_*` variables (see the
[testing guide](../testing-guide.md#commands) for the two it keeps), then
exports `PITHEAD_IMPL` from `PITHEAD_TEST_IMPL` when that is set, so the
existing suites run unchanged under a selection. The Shell
workflow's `shell-block` matrix runs every `run.sh` block twice: once with no
selection (the table default) and once with `PITHEAD_TEST_IMPL` listing every
piece. Until a piece ships a Go binary, every `pithead` call the suites make
in that leg passes through the selection and fallback path and must keep the
assertions of the default leg; the fallback contract itself is asserted per
verb in `tests/stack/standalone/test_impl_launcher.sh`. The leg reaches the Go side only when the job builds
`go/bin/pithead` beside the entry point. The Shell workflow builds it with
`make go-build` in that leg and runs `tests/go-parity/leg_reach.sh`, which fails
when `PITHEAD_TEST_IMPL` does not select `env-render`, when the binary is
missing, or when a render under the selection never reaches the Go helpers.
`tests/stack/lib.sh` exports `PITHEAD_GO_BINARY` for sourced suites whenever
`PITHEAD_TEST_IMPL` is set and `go/bin/pithead` exists.

## The env-render piece

`env-render` moves the byte building of the compose `.env` and the compose
project identity to Go. Bash keeps every other part of the work: it computes
each value, holds the mutation lock, writes `.env` and the Tari wallet sidecar
under `umask 077` with mode 600, and chooses the paths.

When `_pithead_impl_selected env-render` is true, `render_env` and
`compose_project_name` ask the Go binary through a helper mode. The binary is
`$PITHEAD_GO_BINARY` or `go/bin/pithead` beside the entry point. The helper is
selected by `PITHEAD_GO_HELPER`, reads NUL-delimited fields on stdin, and
writes only to stdout. Values travel on stdin and stdout, never in argv, and
the helper writes no log.

- The `config-env` helper (`PITHEAD_GO_HELPER=config-env`): the input is `KEY NUL VALUE NUL` pairs in the
  order of the heredoc in `lib/pithead/33-render-env.sh`, then an empty field,
  the producer's exit status, and a final NUL. The output is the rendered
  bytes plus one terminal `.` byte, so command substitution cannot strip a
  trailing newline. The `PAYOUT_NODE_REMOTE` and `PAYOUT_NODE_PROXY` pairs end
  the list only when `PAYOUT_NODE_REMOTE=true`.
- The `config-compose-project` helper: the input is the `.env` bytes, an
  override flag, the `COMPOSE_PROJECT_NAME` override, `file` or `missing`, and
  the producer's exit status. The output is the project, a warning, and a
  verdict, each NUL-terminated.

Exit status 125 means Go declines and Bash renders unchanged. Go declines a
duplicate or malformed key, invalid UTF-8, NUL, a non-ASCII space, control or
format character in a value, a nonzero producer status, a truncated stream, and
an unknown helper name. For the project identity it also declines a `.env` or
override holding a byte above 0x7f. Bash also skips the helper when the binary
is missing, not executable or unable to start, when the target file or its
directory is not writable, when the locale is not C, POSIX or UTF-8, when
`nocasematch` is set, and when the helper's output lacks the terminal byte. In
each case the bytes equal the run with no selection.

`tests/go-parity/` proves it. `make test-go-parity` runs the `parity` Go tests,
which compare `RenderEnv` and `ComposeProjectName` with the live Bash
`dotenv_render_value` and `compose_project_name` through `env_oracle.sh`, and
`render_parity.sh`, which renders every 2.0.0 input fixture under both
platforms, the remote-payout tail, each quoting trigger and each fallback case
under Bash and under `env-render`, then compares the `.env` bytes and mode.
`make test-go` runs the Go unit tests; `.github/workflows/go.yml` runs both.
