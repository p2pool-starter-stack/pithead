.DEFAULT_GOAL := pithead
.PHONY: pithead test test-dashboard test-clearnet-replay-proof test-frontend test-browser test-patch-coverage go-build test-go test-go-payout-keys-parity test-stack test-netwatch test-compose test-integration test-integration-selftest test-integration-harness-selftest test-os-selftest test-tools test-inventory test-bridge-awk test-fakes test-mini-stack test-tari-config-parse test-container lint lint-sh lint-py lint-path-references lint-js lint-npm-install lint-yaml lint-md lint-proto lint-toml lint-topology lint-bench-refs lint-file-budget lint-pithead-build lint-trivy-parity print-shellcheck-version print-shfmt-version release release-smoke

pithead: scripts/build-pithead.sh dashboard/mining_dashboard/service/logs/redact.sed $(wildcard lib/pithead/*.sh) ## Build the generated CLI
	python3 scripts/build-config-defaults.py --check
	python3 scripts/build-redact-patterns.py --check
	bash scripts/build-pithead.sh

test: lint test-dashboard test-frontend test-stack test-netwatch test-compose test-integration-selftest test-tools test-fakes ## Local checks (Docker required; no live test host)

test-dashboard: pithead ## Dashboard unit/component tests with coverage gate (deps from uv.lock); emits coverage.xml
	cd dashboard && uv run --locked --extra test python -m pytest -n auto \
		--cov=mining_dashboard --cov-report=term-missing --cov-report=xml --cov-fail-under=80

test-clearnet-replay-proof: ## Retained Linux ext4 proof of all 100 marker replay cases
	bash dashboard/tests/service/network/prove-clearnet-replay.sh

test-frontend: pithead ## Frontend logic tests with Node's built-in runner (#632; same invocation as CI)
	cd dashboard/tests/frontend && node --test

test-browser: ## Cross-browser GUI regressions (install locked dependencies first; see testing guide)
	cd dashboard/tests/browser && ./node_modules/.bin/playwright test
	node --test dashboard/tests/browser/backup-download.test.mjs

test-patch-coverage: ## diff-cover (#286) minus its vacuous pass (#1000): >=90% on changed lines (run after test-dashboard)
	bash scripts/lint/patch-coverage.sh

go-build: ## Build the Go helper binary the payout-keys piece selects (go/bin/pithead)
	cd go && go build -o bin/pithead ./cmd/pithead

test-go: go-build ## Go unit tests for the harvested packages and the helper protocol
	cd go && go test ./...

test-go-payout-keys-parity: pithead go-build ## payout-keys Go helpers vs the Bash reference, byte for byte
	bash tests/stack/standalone/test_go_payout_keys_parity.sh

test-stack: pithead ## pithead shell test suite
	bash tests/stack/standalone/test_onion_runtime.sh
	bash tests/stack/standalone/test_impl_launcher.sh
	bash tests/stack/run.sh
	bash tests/stack/standalone/test_tor_recovery.sh
	bash tests/stack/standalone/test_tor_recovery_info.sh
	bash tests/stack/standalone/test_tor_bootstrap_recovery.sh
	bash tests/stack/standalone/test_tor_diagnostics.sh
	bash tests/stack/standalone/test_tor_heal_outage_recovery.sh
	bash tests/stack/standalone/test_tor_lifecycle_receipts.sh
	bash tests/stack/standalone/test_tor_unsaturated_reset.sh
	bash tests/stack/standalone/test_tor_reset.sh
	bash tests/stack/standalone/test_data_reset.sh
	bash tests/stack/standalone/test_directory_linebreaks.sh
	bash tests/stack/standalone/test_os_update_recovery.sh
	bash tests/stack/standalone/test_firstboot_journal.sh
	bash tests/stack/standalone/test_appliance_hugepages.sh
	bash tests/stack/standalone/test_grub_hugepages_real.sh
	python3 tests/stack/standalone/test_clearnet_attestation.py
	python3 tests/stack/standalone/test_stratum_port.py
	python3 tests/stack/standalone/test_quadlet_provenance.py

test-netwatch: ## netwatch passive flow-audit: classifier verdicts + the test-tool coverage guard (no bench, no network)
	@# Tier 1 on purpose. The capture needs a bench; the JUDGEMENT does not, and the judgement is
	@# where a network audit goes wrong — a classifier that silently admits what it does not
	@# recognise reports a clean run on a leaking box. Driven against seeded flows instead.
	bash tests/netwatch/netwatch-selftest.sh
	@# And that the test-harness images stay tracked by dependabot + the CI CVE scan. Without this
	@# the images are "covered" only until someone edits a yaml, and nothing says otherwise.
	bash scripts/install-test-tools.sh --self-test

test-compose: pithead ## Validate Compose hardening and generated Caddyfiles
	bash tests/stack/standalone/test_compose.sh
	bash tests/stack/standalone/test_tari_wallet_permissions.sh
	bash tests/stack/standalone/test_caddyfile.sh
	bash tests/stack/standalone/test_compose_remote_payout.sh

test-integration-selftest: pithead ## Integration harness logic and local transport fixtures (no live host needed)
	@result=0; home=$$(mktemp -d); trap 'rm -rf "$$home"' EXIT; for t in tests/integration/selftest/*.sh tests/os/selftest*.sh; do \
		env -i PATH=/usr/local/bin:/usr/bin:/bin HOME="$$home" bash "$$t" || { suite_rc=$$?; echo "$$t failed (exit $$suite_rc)" >&2; result=1; }; \
	done; exit $$result

test-integration-harness-selftest: pithead
	@result=0; home=$$(mktemp -d); trap 'rm -rf "$$home"' EXIT; for t in tests/integration/selftest/*.sh; do \
		env -i PATH=/usr/local/bin:/usr/bin:/bin HOME="$$home" bash "$$t" || { suite_rc=$$?; echo "$$t failed (exit $$suite_rc)" >&2; result=1; }; \
	done; exit $$result

test-os-selftest: pithead
	@result=0; home=$$(mktemp -d); trap 'rm -rf "$$home"' EXIT; for t in tests/os/selftest*.sh; do \
		env -i PATH=/usr/local/bin:/usr/bin:/bin HOME="$$home" bash "$$t" || { suite_rc=$$?; echo "$$t failed (exit $$suite_rc)" >&2; result=1; }; \
	done; exit $$result

test-tools: pithead
	python3 tests/stack/standalone/test_monero_backups.py
	python3 tests/integration/test_selftest_runner.py
	python3 tests/tools/test_lmdb_build.py
	python3 tests/stack/standalone/test_donation_destination.py
	bash scripts/lint/test-sanitize-test-log.sh
	bash scripts/lint/test-package-appliance.sh
	bash scripts/release/capture-packages.sh --self-test
	python3 scripts/watch/test-os-package-watch.py
	python3 scripts/lint/test-ci-uv-install.py
	python3 scripts/lint/test-browser-workflow.py
	python3 scripts/lint/test-dependabot-coverage.py
	python3 scripts/lint/test-dependabot-guard.py
	python3 scripts/lint/test-ci-image-registries.py
	python3 scripts/lint/proof-manifest.py --check
	python3 scripts/lint/test-proof-manifest.py
	python3 tests/stack/standalone/test_tor_saturated_fixture.py
	python3 tests/stack/standalone/test_monero_download.py
	python3 tests/stack/standalone/test_appliance_release_docs.py
	bash scripts/watch/tor-bump.sh --self-test
	bash scripts/watch/pin-bump.sh --self-test
	bash scripts/watch/security-issue.sh --self-test
	for w in tor-bump pin-bump; do f=.github/workflows/$$w.yml; grep -Eq '^    environment: pin-bump$$' $$f && grep -Fq 'uses: actions/create-github-app-token@' $$f && ! grep -Fvx '          GH_TOKEN: $${{ github.token }}' $$f | grep -Eq 'github\.token|GITHUB_TOKEN' && [ "$$(grep -Fxc '          GH_TOKEN: $${{ github.token }}' $$f)" = 1 ] && awk '/^      - name: / { r = ($$0 ~ /Report the failed run/) } /^          GH_TOKEN: \$$\{\{ github\.token \}\}$$/ { exit !r }' $$f && grep -Eq '^      issues: write$$' $$f && grep -Fq 'permission-pull-requests: write' $$f && ! grep -Fq 'permission-issues' $$f && grep -Fxq '        if: failure()' $$f && awk '/uses: actions\/checkout@/ { k = NR } /name: Check the pin-bump App settings/ { c = NR } /name: Push the bump and open its PR/ { p = NR } END { exit !(k && c && p && k < c && c < p) }' $$f || { echo "$$f: the bump job must run in the pin-bump environment, check the App settings first, write only with the App token and report a failed run" >&2; exit 1; }; done
	bash tests/watch/test-find-open-issue.sh
	bash tests/watch/test-stale-bump-branches.sh
	bash tests/watch/test-trivyignore-publish.sh
	bash tests/watch/test-pin-watch-report.sh
	python3 tests/watch/test-watch-workflow-steps.py
	python3 tests/watch/test-sweep-workflow-steps.py
	sed -n '/^  shell-block:$$/,/^  shell-fragment:$$/p' .github/workflows/shell.yml | grep -Eq '^    timeout-minutes: 15( |$$)'
	sed -n '/^  shell-fragment:$$/,/^  shell:$$/p' .github/workflows/shell.yml | grep -Eq '^    timeout-minutes: 12( |$$)'
	sed -n '/^  shell:$$/,/^  shell-standalone:$$/p' .github/workflows/shell.yml | grep -Eq '^    timeout-minutes: 5( |$$)'
	python3 scripts/lint/test-shell-aggregate.py
	sed -n '/^  pull_request:$$/,/^permissions:$$/p' .github/workflows/integration-mini-stack.yml | grep -Fqx '      - "lib/pithead/**"'

test-bridge-awk: pithead
	bash tests/stack/standalone/test_bridge_awk.sh

test-fakes: ## Fake-daemon contract test — real dashboard clients vs controllable fakes (no docker)
	uv run --locked --project dashboard --extra test python -m pytest tests/integration/fakes -q

test-mini-stack: pithead ## Fake-daemon docker mini-stack end-to-end (needs docker and passwordless sudo; CI)
	bash tests/integration/mini-stack/run-mini-stack.sh
	bash tests/integration/mini-stack/test-boot-health-proxy.sh

test-tari-config-parse: pithead ## Feed the rendered Tari config to the pinned minotari_node image (needs docker; CI, #2341)
	bash tests/stack/standalone/test_tari_config_parse.sh

# The Linux toolchain as an image (#2078), so a contributor on macOS or Windows gets the verdict CI
# gets instead of the refusal #2041 installed. Pass any target or command through ARGS:
#   make test-container ARGS="make test-stack"   /   ARGS=bash   /   ARGS=--build
test-container: ## Run the suite in the pinned Linux image (any host with docker)
	bash scripts/test-container.sh $(ARGS)

test-inventory: ## Write the test coverage inventory to docs/dev/test-inventory.md (generated, git-ignored)
	bash tests/inventory.sh > docs/dev/test-inventory.md

# End-to-end matrix against a REAL test server (issue #54). Needs a provisioned box; pass
# connection + options through ARGS, e.g.:
#   make test-integration ARGS="--host miner@10.0.0.5 --dir pithead --lifecycle"
# See docs/dev/integration-testing.md.
test-integration: pithead ## Run the live config-matrix integration suite (requires a test box; pass ARGS=...)
	bash tests/integration/run.sh $(ARGS)

# The shellcheck version this repo's lint gate MEANS, and the ONE place it is written (#1679).
# `lint-sh` refuses to run on any other version, and ci.yml's installer derives its download URL
# from this variable (`make -s print-shellcheck-version`), so the pin cannot drift between the two.
# Bumping it here is most of the bump: ci.yml's sha256 line is tied to one tarball and fails loudly
# until it is updated to match.
SHELLCHECK_VERSION := 0.11.0

# shfmt, on the same terms and for the same reason (#1688): its formatting moves between releases,
# so a skewed version reds `make lint` on the release box for diffs the merge gate never saw. Was a
# literal in ci.yml until now. Bumping it here is likewise most of the bump — ci.yml's shfmt sha256
# is tied to one binary and fails loudly until it matches.
SHFMT_VERSION := 3.13.1

SHELLCHECK_FILE_BUDGET := 120

print-shellcheck-version: ## Print the pinned shellcheck version (ci.yml's installer reads this)
	@echo $(SHELLCHECK_VERSION)

print-shfmt-version: ## Print the pinned shfmt version (ci.yml's installer reads this)
	@echo $(SHFMT_VERSION)

lint: lint-sh lint-py lint-js lint-yaml lint-md lint-docs-voice lint-path-references lint-operator-strings lint-topology lint-bench-refs lint-file-budget lint-pithead-build lint-trivy-parity lint-proto lint-toml ## Lint/format-check every surface

# Shellcheck runs once per file, four at a time (#2632): a single invocation over every
# script accumulated memory across files (6.1 GB RSS) and used one core for ~351 s. `-x`
# keeps each file's sourced context, which a single invocation had supplied by following
# only the files it was handed. tests/stack/run.sh stays a separate call without `-x`:
# following its sources inlines the entire suite into one analysis root, which exhausted
# CI memory (#1333). List every module below so none escapes linting.
lint-sh: pithead ## shellcheck + shfmt over the CLI, build/* + dashboard/ container scripts, release + test scripts
	@# Refuse a version that is not the pin BEFORE linting anything: a different shellcheck reports
	@# different findings over identical files, so its verdict is not this gate's (#1679).
	@have=$$(shellcheck --version 2>/dev/null | awk '/^version:/ {print $$2}'); \
		[ "$$have" = "$(SHELLCHECK_VERSION)" ] || { \
			echo "lint-sh: shellcheck $${have:-not found} is not the pinned $(SHELLCHECK_VERSION) — its findings are not this gate's."; \
			echo "lint-sh: install the pin (see docs/dev/release-server.md) or run the gate in CI."; exit 1; }
	@# And shfmt, up here beside it rather than down at its own line: a wrong shfmt should not be
	@# discovered AFTER the shellcheck pass, which is the expensive half. `shfmt --version` prints a
	@# LEADING v on upstream release builds (v3.13.1) and a bare number on some distro builds
	@# (3.8.0) — both measured — so the comparison strips it instead of pinning the printed form.
	@have=$$(shfmt --version 2>/dev/null | sed 's/^v//'); \
		[ "$$have" = "$(SHFMT_VERSION)" ] || { \
			echo "lint-sh: shfmt $${have:-not found} is not the pinned $(SHFMT_VERSION) — its formatting is not this gate's."; \
			echo "lint-sh: install the pin (see docs/dev/release-server.md) or run the gate in CI."; exit 1; }
	printf '%s\0' pithead pithead-completion.bash install.sh scripts/*.sh scripts/*/*.sh build/*/*.sh dashboard/*.sh \
		tests/stack/lib.sh tests/stack/test-*.sh tests/stack/test_setup_build_interrupt.sh tests/stack/*/*.sh \
		tests/inventory.sh tests/integration/*.sh tests/integration/*/*.sh \
		os/installer/pithead-install os/build-image.sh os/bake-images.sh os/rootfs/*.sh os/rauc/*.sh os/overlay/pithead-sync \
		os/overlay/pithead-data-reset os/overlay/pithead-mount-generator os/overlay/pithead-ssh-host-keys \
		os/overlay/pithead-machine-id os/overlay/pithead-media-config os/overlay/pithead-hugepages os/overlay/pithead-address-watch os/overlay/pithead-miner-recovery os/overlay/pithead-serial-port-present os/overlay/pithead-overlay-heal \
		os/overlay/pithead-journal-persist os/overlay/pithead-boot os/overlay/pithead-boot-stack-health os/overlay/pithead-boot-version os/overlay/pithead-tor \
		tests/os/*.sh tests/os/*/*.sh tests/netwatch/*.sh \
		| xargs -0 -n 1 -P 4 bash scripts/lint/shellcheck-budget.sh $(SHELLCHECK_FILE_BUDGET)
# CLI slices are checked through the generated pithead above: their semantic context
# depends on concatenation order. Listing them separately duplicates a large analysis
# and reports false unused-global warnings. shfmt checks every slice independently.
	shellcheck --severity=warning tests/stack/run.sh
	@test -n "$$(git ls-files '*.sh' | grep -v '^docs/research/')" || { echo "lint-sh: zero tracked *.sh files — refusing a vacuous pass"; exit 1; }
	shfmt -i 4 -d pithead pithead-completion.bash os/installer/pithead-install os/overlay/pithead-miner-recovery $(shell git ls-files '*.sh' | grep -v '^docs/research/')

lint-py: ## ruff lint + format check on all repo Python (ruff runs via uv from the locked dev extra)
	uv run --locked --project dashboard --extra dev ruff check .
	uv run --locked --project dashboard --extra dev ruff format --check .

lint-npm-install:
	cd .config && npm ci --prefer-offline --ignore-scripts

lint-js: lint-npm-install ## Biome lint + format check on the static frontend (config: biome.json)
	.config/node_modules/.bin/biome check .

lint-yaml: ## yamllint over all tracked YAML (config: .config/yamllint.yml)
	uvx yamllint -c .config/yamllint.yml $(shell git ls-files '*.yml' '*.yaml')

lint-md: lint-npm-install ## markdownlint over all Markdown (config: .config/.markdownlint-cli2.jsonc)
	.config/node_modules/.bin/markdownlint-cli2 --config .config/.markdownlint-cli2.jsonc

lint-docs-voice: ## Fail if banned marketing words appear in prose docs (house voice: docs/dev/STYLE.md)
	bash scripts/lint/lint-docs-voice.sh --self-test
	bash scripts/lint/lint-docs-voice.sh

lint-path-references: ## Fail if a repo path named in a comment, docstring, doc or `source` does not resolve (#1105, #2005)
	bash scripts/lint/lint-path-references.sh --self-test
	bash scripts/lint/lint-path-references.sh

lint-operator-strings: pithead ## Fail if a #NNN issue/PR number or a bare docs/ path leaks into pithead or dashboard operator-facing text (#755, #1024)
	bash scripts/lint/lint-operator-strings.sh --self-test
	bash scripts/lint/lint-operator-strings.sh

lint-topology: ## Fail if a real-looking IPv6/IPv4/hostname/path/user@host literal leaks into the repo (generic classes only)
	bash scripts/lint/lint-topology-classes.sh --self-test
	bash scripts/lint/lint-topology-classes.sh

lint-bench-refs: ## Fail if a shipped file names the private CI/runner tooling; look-alike allow-list documented in CONTRIBUTING.md (#4245)
	bash scripts/lint/lint-bench-refs.sh --self-test
	bash scripts/lint/lint-bench-refs.sh

lint-file-budget: ## Fail if a tracked file crosses the 800-line hard ceiling, or an existing offender grows past its docs/dev/file-budget.tsv ceiling (#1105 Phase 0)
	bash scripts/lint/lint-file-budget.sh --self-test
	FILE_BUDGET_BASE_REF="$$(git rev-parse HEAD)" bash scripts/lint/selftest-file-budget-release.sh
	bash scripts/lint/lint-file-budget.sh

lint-pithead-build: ## Test the generated CLI build and its ordering/refusal guards
	bash scripts/build-pithead.sh --self-test

lint-trivy-parity: ## Fail if a gate workflow's install-trivy version: (the one line that decides the engine) drifts from the version scripts/watch/trivyignore-watch.sh scans with (#1290), or if the cached-installer shape that makes it the only pin breaks (#2214)
	bash scripts/watch/trivyignore-watch.sh --self-test
	bash scripts/watch/trivyignore-watch.sh --check-parity
	bash scripts/lint/lint-trivy-installer-cache.sh --self-test
	bash scripts/lint/lint-trivy-installer-cache.sh

BUF_IMAGE := mirror.gcr.io/bufbuild/buf:1.71.0

lint-proto: ## buf lint + build on the vendored Tari protos (config: .../tari/proto/buf.yaml)
	cd dashboard/mining_dashboard/client/tari/proto && \
		docker pull $(BUF_IMAGE) && \
		docker run --rm -v "$$PWD":/workspace --workdir /workspace $(BUF_IMAGE) lint && \
		docker run --rm -v "$$PWD":/workspace --workdir /workspace $(BUF_IMAGE) build

lint-toml: lint-npm-install ## taplo TOML format check (config: .config/taplo.toml)
	@test -n "$$(git ls-files '*.toml')" || { echo "lint-toml: zero tracked TOML files — refusing a vacuous pass"; exit 1; }
	git ls-files -z '*.toml' | xargs -0 .config/node_modules/.bin/taplo fmt --check --config .config/taplo.toml

# Cut a release from the private build/test server — GHCR publish, gated on the test suite +
# the #54 integration matrix (issue #44). Pass options through ARGS, e.g. a safe plan-only preview:
#   make release ARGS="--dry-run"
# See docs/dev/releasing.md.
release: ## Cut a versioned release (build -> stage -> smoke -> promote -> publish). Pass ARGS=...
	bash scripts/release/release.sh $(ARGS)

# Post-publish smoke test (#459) — run ONCE, right after `make release` publishes vX.Y.Z. Real
# cosign verify of the published bundle + images, and (with ARGS="--upgrade DIR") the real #59
# one-click upgrade against a previous-release install. See docs/dev/releasing.md § Post-publish smoke.
#   make release-smoke                         # verify the just-published version's signature/bundle
#   make release-smoke ARGS="--upgrade /srv/code/previous"   # + drive the real #59 upgrade
release-smoke: ## Post-publish: real cosign verify + real #59 upgrade against the published bundle. Pass ARGS=...
	bash scripts/release/release-smoke.sh $(ARGS)
