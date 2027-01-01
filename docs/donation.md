# Project donations

Pithead accepts one-off XMR transfers at the address in the [README](../README.md#-donate).

Hashpower donation ships dark. The shipped destination fields are empty, so the
routing code stays inert until an owner-approved PR bakes a destination in. With
`donation.enabled` false or the destination unavailable, the switching controller
sends the same two-pool payloads it sent before this feature existed.

When the destination is available and `donation.enabled` is true, the controller
plans each cycle with `service/donation/planner.py` and executes it with
`service/donation/executor.py`: the XvB slice (if any), a P2Pool remainder, then
the project slice. The project pool uses the fixed login `pithead-project`, the
destination endpoint, `pass` `x`, and `coin` `monero`; it carries a per-pool
`socks5` only when `donation.tor` is true. The local P2Pool pool never carries
`socks5`. The project mode label is `PROJECT`. A cycle that reaches its accounting, or fails a switch, writes one
`donation_history` row and updates the `donation_state` record, so a restart
resumes the accrued debt. While workers are rejected, no switching happens and no
debt is credited. A project slice that is already running is checked every 30
seconds. When rejection is seen, the slice stops at that check and credits the time
it ran up to that check. A slice that is rejected before its first tick credits
nothing and leaves the debt as it was. A P2Pool dwell that ends early (the decision
changed, or XvB is below its tier) ends the cycle: the debt is credited for the time
actually spent, no project slice starts, and the loop decides again at once. A
failed switch to the XvB, P2Pool or project pool stops the cycle at that segment:
the debt is kept, a `donation_history` row with `ok` false is written, and the loop
waits 30 seconds before it decides again. When a trimmed slice leaves debt behind, the state records
`reduced` with `reduced_percent`: the configured percent scaled by the share of
the accrued debt that the slice delivered. Every donation decision logs a line
prefixed `donation:` (slice start and end, route, fallback, planner refusal,
early dwell end, cut-short slice, abandoned switch, and the per-cycle estimate).

The destination belongs to the image, outside operator configuration. Its source is
`dashboard/mining_dashboard/config/donation.json`; only
`dashboard/mining_dashboard/config/donation_destination.py` loads it. The loader
reads no environment variables or operator config. Tests may supply a fixture path.
A missing, unreadable or malformed destination returns `available: false` with a
field-specific reason that omits the supplied value.

A destination needs a recipient of 1–40 characters, a 95-character primary Monero
address, an endpoint with a port from 1 to 65535, and an `onion` or `clearnet` kind.
Onion endpoints use a 56-character base32 host followed by `.onion` and no TLS
fingerprint. Clearnet endpoints require a 64-character hexadecimal TLS fingerprint,
and the project pool sends it to the proxy as `tls-fingerprint` in lower case with
`tls` set, so a clearnet endpoint is certificate-pinned whether or not `donation.tor`
is true.
The Python loader checks address shape; the stack test uses the existing
`monero_address_type` checksum gate.

Changing the destination requires an owner-approved PR. Update the SHA-256 pin in
`dashboard/tests/config/test_donation_destination.py` in that PR and align every
project address in the README, this guide and [privacy guide](privacy.md).
The dashboard provenance test checks every byte of the file. The repository-wide
reader and documentation checks run with the checksum test through `make test-tools`,
where the complete source checkout is available. While the shipped address is
empty, the checksum and documentation drift checks explicitly report that they
skip it; the checksum fixture still runs.
