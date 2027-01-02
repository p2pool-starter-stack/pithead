# Project donations

Pithead accepts one-off XMR transfers at the address in the [README](../README.md#-donate).

Hashpower donation is under development and unavailable. The shipped destination
fields are empty; this adds no setting, mining route or network connection.

The destination belongs to the image, outside operator configuration. Its source is
`dashboard/mining_dashboard/config/donation.json`. The dashboard loads it through
`dashboard/mining_dashboard/config/donation_destination.py`, and the CLI reads it
in `lib/pithead/02f-host-egress-audit.sh` to decide whether an available clearnet
destination justifies the xmrig-proxy firewall exemption. The loader reads no
environment variables or operator config. Release bundles and the appliance image ship
the file at the same relative path for the CLI. The CLI honours a
`DONATION_DESTINATION_FILE` path override that exists for tests; `pithead egress-status`
runs without it, so do not set it on a live host.
A missing, unreadable or malformed destination returns `available: false` with a
field-specific reason that omits the supplied value.

A destination needs a recipient of 1–40 characters, a 95-character primary Monero
address, an endpoint with a port from 1 to 65535, and an `onion` or `clearnet` kind.
Onion endpoints use a 56-character base32 host followed by `.onion` and no TLS
fingerprint. Clearnet endpoints require a 64-character hexadecimal TLS fingerprint.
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
