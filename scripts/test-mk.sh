#!/usr/bin/env bash
#
# MIT License
#
# Copyright (c) 2026 Roberto Leinardi
#
# Permission is hereby granted, free of charge, to any person obtaining a copy
# of this software and associated documentation files (the "Software"), to deal
# in the Software without restriction, including without limitation the rights
# to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
# copies of the Software, and to permit persons to whom the Software is
# furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included in all
# copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
# IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
# FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
# AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
# LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
# OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
# SOFTWARE.
#
# Smoke-tests every shared snippet the way a consumer includes it: each .mk file
# must parse together with help.mk, list its documented targets in `make help`,
# and survive being included twice (the include guards). Then dry-runs the
# recipes listed in RECIPES below, which pins what a target runs, not only that
# it parses.

set -euo pipefail
# A developer's cargo directories would steer the fake cargo and the metadata read.
unset CARGO_TARGET_DIR CARGO_BUILD_TARGET_DIR CARGO_BUILD_BUILD_DIR

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# The snippets a snippet needs included before it, as a consumer lists them.
needs() {
	case $1 in
	rust-release.mk) echo rust.mk ;;
	image.mk) echo rust.mk docker.mk rust-release.mk ;;
	*) ;;
	esac
}

fail=0
for mk in "$ROOT"/.mk/*.mk; do
	name=$(basename "$mk")
	needed=$(for n in $(needs "$name"); do printf 'include %s/.mk/%s\n' "$ROOT" "$n"; done)
	cat >"$WORK/Makefile" <<MAKEFILE
REPO_ROOT := $WORK
include $ROOT/.mk/help.mk
$needed
include $mk
include $mk
MAKEFILE
	if ! out=$(make --no-print-directory -C "$WORK" help 2>&1); then
		echo "FAIL - $name: make help failed"
		while IFS= read -r line; do printf '       %s\n' "$line"; done <<<"$out"
		fail=1
		continue
	fi
	if grep -q 'warning: overriding recipe' <<<"$out"; then
		echo "FAIL - $name: including it twice redefines recipes (missing include guard)"
		fail=1
		continue
	fi
	echo "ok   - $name"
done

# Recipe expectations, one per line: <snippets>|<make arguments>|<expected line>.
# The snippets (space-separated, in include order) are included with help.mk
# only, so a recipe that leans on a target from a snippet not listed fails here.
# `make -n` prints the recipe without running it; the expected line must appear
# in it verbatim. The work directory holds a web/ app with only its manifest and
# lockfile, so web.mk's install stamp is always out of date there.
RECIPES=$(
	cat <<'EOF'
help.mk|help|  | awk 'BEGIN {print "\nTargets:"} { i = index($0, ":"); printf "  \033[36m%-24s\033[0m %s\n", substr($0, 1, i - 1), substr($0, i + 1) }'
ansible-vault.mk|vault-decrypt ENV=dev|ansible-vault decrypt \
ansible-vault.mk|vault-decrypt ENV=dev ANSIBLE_VAULT=/opt/ansible/bin/ansible-vault|/opt/ansible/bin/ansible-vault decrypt \
password.mk|password|head -c 4096 /dev/urandom | env LC_ALL=C tr -dc 'A-Za-z0-9_.+=,-' | cut -c 1-99
go.mk|go-lint|pre-commit run "golangci-lint-full" --all-files
go.mk|go-lint GO_LINT_HOOK=golangci-lint-repo-mod|pre-commit run "golangci-lint-repo-mod" --all-files
web.mk|web-build WEB_DIR=web|npm --prefix "web" ci
web.mk|web-build WEB_DIR=web|npm --prefix "web" run build
web.mk|web-lint WEB_DIR=web|npm --prefix "web" run typecheck
web.mk|build WEB_DIR=web WEB_BUILD_NEXT=help|make help
web.mk go.mk|build WEB_DIR=web|make go-build
web.mk rust.mk|build WEB_DIR=web|make rust-dist
rust.mk|rust-build|cargo build --workspace --all-targets --all-features --locked
rust.mk|rust-build RUST_STAMP_PREFIX=MYAPP GIT_VERSION=v1.2.3 GIT_COMMIT=abc BUILD_DATE=d|MYAPP_VERSION="v1.2.3" MYAPP_COMMIT="abc" MYAPP_DATE="d" cargo build --workspace --all-targets --all-features --locked
rust.mk|rust-clippy RUST_FEATURES=|cargo clippy --workspace --all-targets  --locked -- -D warnings
rust.mk|rust-dist BIN_NAME=myapp|cargo build --release --locked --bin "myapp"
rust.mk|rust-dist BIN_NAME=myapp CARGO_TARGET_DIR=/tmp/t|cp "/tmp/t/release/myapp" "dist/myapp"
rust.mk|rust-run RUST_RUN_BIN=myapp ARGS=--help|cargo run --locked --bin "myapp" -- --help
rust.mk|rust-run RUST_STAMP_PREFIX=MYAPP RUST_RUN_UNSTAMPED=1 RUST_RUN_BIN=myapp ARGS=--help GIT_VERSION=v1 GIT_COMMIT=c BUILD_DATE=d|MYAPP_VERSION="v1" MYAPP_COMMIT="c" MYAPP_DATE="d" cargo run --locked --config "target.'cfg(all())'.runner='env -u MYAPP_VERSION -u MYAPP_COMMIT -u MYAPP_DATE'" --bin "myapp" -- --help
rust.mk|rust-run RUST_RUN_UNSTAMPED=1 RUST_RUN_BIN=myapp ARGS=--help|cargo run --locked --bin "myapp" -- --help
rust.mk|rust-run RUST_STAMP_PREFIX=MYAPP RUST_RUN_BIN=myapp ARGS=--help GIT_VERSION=v1 GIT_COMMIT=c BUILD_DATE=d|MYAPP_VERSION="v1" MYAPP_COMMIT="c" MYAPP_DATE="d" cargo run --locked --bin "myapp" -- --help
rust.mk|rust-deny|set -- --workspace; for arg do shift; [ "$arg" = --locked ] || set -- "$@" "$arg"; done; \
rust.mk|rust-deny|cargo deny --locked "$@" check
rust.mk|rust-deny RUST_DENY_ARGS=--locked RUST_DENY_ARGS+=--exclude-dev|set -- --locked --exclude-dev; for arg do shift; [ "$arg" = --locked ] || set -- "$@" "$arg"; done; \
rust.mk|rust-deny-offline|set -- --workspace; for arg do shift; case "$arg" in --locked|--offline|--frozen) ;; *) set -- "$@" "$arg" ;; esac; done; \
rust.mk|rust-deny-offline|cargo deny --frozen "$@" check bans licenses sources
rust.mk|rust-deny-shipped RUST_DENY_SHIPPED=Cargo.toml:deny-shipped.toml|cargo deny --locked --manifest-path "Cargo.toml" --config "deny-shipped.toml" check bans
rust.mk|rust-deny-shipped RUST_DENY_SHIPPED=crates/a/Cargo.toml:deny-a.toml RUST_DENY_SHIPPED+=crates/b/Cargo.toml:deny-b.toml|cargo deny --locked --manifest-path "crates/a/Cargo.toml" --config "deny-a.toml" check bans
rust.mk|rust-deny-shipped RUST_DENY_SHIPPED=crates/a/Cargo.toml:deny-a.toml RUST_DENY_SHIPPED+=crates/b/Cargo.toml:deny-b.toml|cargo deny --locked --manifest-path "crates/b/Cargo.toml" --config "deny-b.toml" check bans
rust.mk|rust-build RUST_STAMP_PREFIX=MYAPP RUST_BUILD_ENV=|cargo build --workspace --all-targets --all-features --locked
rust.mk|rust-dist BIN_NAME=myapp RUST_DIST_PROFILE=dist-local|cargo build --profile "dist-local" --locked --bin "myapp"
rust.mk|rust-dist BIN_NAME=myapp RUST_DIST_PROFILE=dist-local|cp "target/dist-local/myapp" "dist/myapp"
rust.mk|rust-dist BIN_NAME=myapp RUST_DIST_PROFILE=dev CARGO_TARGET_DIR=/tmp/t|cp "/tmp/t/debug/myapp" "dist/myapp"
rust.mk|rust-dist RUST_STAMP_PREFIX=MYAPP RUST_BUILD_ENV= GIT_VERSION=v1 GIT_COMMIT=abc BUILD_DATE=d|MYAPP_VERSION="v1" MYAPP_COMMIT="abc" MYAPP_DATE="d" cargo build --release --locked --bin "app"
rust.mk|rust-clean-stale|cargo sweep --time "7"
rust.mk|rust-clean-stale RUST_SWEEP_DAYS=30|cargo sweep --time "30"
rust.mk|rust-clean-stale|cargo sweep --installed
rust.mk|rust-pin-bump REPO_ROOT=/r TAG=v1.2.3 RUST_PIN_URL=https://github.com/o/r|cd "/r" && "python3" -c "import os, textwrap; exec(compile(textwrap.dedent(os.environ['_RUST_PIN_BUMP_SCRIPT']), 'rust-pin-bump', 'exec'))" --tag "v1.2.3" --url "https://github.com/o/r" --cargo "cargo" --marker "rust-pin-current"
rust.mk|rust-pin-bump REPO_ROOT=/r TAG=v1.2.3 RUST_PIN_URL=https://github.com/o/r RUST_PIN_DOCS=AGENTS.md RUST_PIN_DOCS+=docs/ledger.md RUST_PIN_DOC_MARKER=pin-now RUST_PIN_PYTHON=python3.12|cd "/r" && "python3.12" -c "import os, textwrap; exec(compile(textwrap.dedent(os.environ['_RUST_PIN_BUMP_SCRIPT']), 'rust-pin-bump', 'exec'))" --tag "v1.2.3" --url "https://github.com/o/r" --cargo "cargo" --marker "pin-now" --doc "AGENTS.md" --doc "docs/ledger.md"
web.mk|web-build WEB_DIR=web WEB_DIST_SYNC_DIR=web/dist|npm --prefix "web" run build -- --outDir ".dist-staging" --emptyOutDir && rsync -r --checksum --delete "web/.dist-staging/" "web/dist/"
web.mk|build WEB_DIR=web|echo "build: set WEB_BUILD_NEXT to the target that builds the binary embedding the web app" >&2; exit 2
rust.mk rust-release.mk|rust-release-binaries BIN_NAME=myapp REPO_ROOT=/r RUST_RELEASE_RUSTFLAGS=F RUST_RELEASE_TARGET_DIR=/r/target|RUSTFLAGS="F"  cargo zigbuild --release --locked --target "x86_64-unknown-linux-musl" --bin myapp
rust.mk rust-release.mk|rust-release-binaries BIN_NAME=myapp REPO_ROOT=/r RUST_RELEASE_RUSTFLAGS=F RUST_RELEASE_TARGET_DIR=/r/target|cp "/r/target/aarch64-unknown-linux-musl/release/myapp" "/r/dist/myapp-linux-arm64"
rust.mk rust-release.mk|rust-release-binaries BIN_NAME=myapp REPO_ROOT=/r RUST_RELEASE_RUSTFLAGS=F RUST_RELEASE_TARGET_DIR=/tmp/t|cp "/tmp/t/aarch64-unknown-linux-musl/release/myapp" "/r/dist/myapp-linux-arm64"
rust.mk rust-release.mk|rust-release-checksums BIN_NAME=myapp REPO_ROOT=/r|cd "/r/dist" && sha256sum "myapp-linux-amd64" "myapp-linux-arm64" > checksums.txt
rust.mk rust-release.mk|rust-release-binaries RUST_RELEASE_BINS=controller RUST_RELEASE_BINS+=agent RUST_RELEASE_PLATFORMS=linux/amd64 REPO_ROOT=/r RUST_RELEASE_RUSTFLAGS=F RUST_STAMP_PREFIX=APP GIT_VERSION=v1 GIT_COMMIT=c BUILD_DATE=d RUST_RELEASE_TARGET_DIR=/r/target|RUSTFLAGS="F"  APP_VERSION="v1" APP_COMMIT="c" APP_DATE="d" cargo zigbuild --release --locked --target "x86_64-unknown-linux-musl" --bin controller --bin agent
rust.mk rust-release.mk|rust-release-binaries RUST_RELEASE_BINS=controller RUST_RELEASE_BINS+=agent RUST_RELEASE_PLATFORMS=linux/amd64 REPO_ROOT=/r RUST_RELEASE_RUSTFLAGS=F RUST_RELEASE_TARGET_DIR=/r/target|cp "/r/target/x86_64-unknown-linux-musl/release/controller" "/r/dist/controller-linux-amd64"
rust.mk rust-release.mk|rust-release-binaries RUST_RELEASE_BINS=controller RUST_RELEASE_BINS+=agent RUST_RELEASE_PLATFORMS=linux/amd64 REPO_ROOT=/r RUST_RELEASE_RUSTFLAGS=F RUST_RELEASE_TARGET_DIR=/r/target|cp "/r/target/x86_64-unknown-linux-musl/release/agent" "/r/dist/agent-linux-amd64"
rust.mk rust-release.mk|rust-release-checksums RUST_RELEASE_BINS=controller RUST_RELEASE_BINS+=agent REPO_ROOT=/r|cd "/r/dist" && sha256sum "controller-linux-amd64" "controller-linux-arm64" "agent-linux-amd64" "agent-linux-arm64" > checksums.txt
rust.mk rust-release.mk|rust-release-darwin-binaries RUST_RELEASE_DARWIN_PLATFORMS=darwin/arm64 BIN_NAME=myapp REPO_ROOT=/r RUST_RELEASE_RUSTFLAGS=F RUST_RELEASE_TARGET_DIR=/r/target|RUSTFLAGS="F" ZERO_AR_DATE=1  cargo build --release --locked --target "aarch64-apple-darwin" --bin myapp
rust.mk rust-release.mk|rust-release-darwin-binaries RUST_RELEASE_DARWIN_PLATFORMS=darwin/arm64 BIN_NAME=myapp REPO_ROOT=/r RUST_RELEASE_RUSTFLAGS=F RUST_RELEASE_TARGET_DIR=/r/target|cp "/r/target/aarch64-apple-darwin/release/myapp" "/r/dist/myapp-darwin-arm64"
rust.mk rust-release.mk|rust-release-darwin-binaries RUST_RELEASE_DARWIN_PLATFORMS=darwin/amd64 RUST_RELEASE_BINS=controller RUST_RELEASE_BINS+=agent REPO_ROOT=/r RUST_RELEASE_RUSTFLAGS=F RUST_STAMP_PREFIX=APP GIT_VERSION=v1 GIT_COMMIT=c BUILD_DATE=d RUST_RELEASE_TARGET_DIR=/tmp/t|RUSTFLAGS="F" ZERO_AR_DATE=1  APP_VERSION="v1" APP_COMMIT="c" APP_DATE="d" cargo build --release --locked --target "x86_64-apple-darwin" --bin controller --bin agent
rust.mk rust-release.mk|rust-release-darwin-binaries RUST_RELEASE_DARWIN_PLATFORMS=darwin/amd64 RUST_RELEASE_BINS=controller RUST_RELEASE_BINS+=agent REPO_ROOT=/r RUST_RELEASE_RUSTFLAGS=F RUST_RELEASE_TARGET_DIR=/tmp/t|cp "/tmp/t/x86_64-apple-darwin/release/agent" "/r/dist/agent-darwin-amd64"
rust.mk rust-release.mk|rust-release-checksums BIN_NAME=myapp REPO_ROOT=/r RUST_RELEASE_SHIPPED_PLATFORMS=linux/amd64 RUST_RELEASE_SHIPPED_PLATFORMS+=darwin/arm64|cd "/r/dist" && sha256sum "myapp-linux-amd64" "myapp-darwin-arm64" > checksums.txt
rust.mk rust-release.mk|rust-release-binaries RUST_RELEASE_PREREQS=rust-fmt REPO_ROOT=/r RUST_RELEASE_RUSTFLAGS=F RUST_RELEASE_TARGET_DIR=/r/target|cargo fmt --all
rust.mk docker.mk rust-release.mk image.mk|image-build-prebuilt BIN_NAME=myapp REPO_ROOT=/r IMAGE_PLATFORM=linux/arm64 GIT_VERSION=v1 GIT_COMMIT=c BUILD_DATE=d|docker buildx build --load --platform "linux/arm64" --target prebuilt --build-context dist="/r/dist" -f "deployments/docker/Dockerfile" -t "myapp:prebuilt-linux-arm64" --build-arg VERSION="v1" --build-arg COMMIT="c" --build-arg DATE="d" "."
rust.mk docker.mk rust-release.mk image.mk|image-test BIN_NAME=myapp REPO_ROOT=/r IMAGE_PLATFORM=linux/arm64 IMAGE_TEST_TIER=reduced GIT_VERSION=v1 GIT_COMMIT=c BUILD_DATE=d|"/r/scripts/image-test.sh" --tier "reduced" --image "myapp:prebuilt-linux-arm64" --platform "linux/arm64" --binary "/r/dist/myapp-linux-arm64" --expect-version "v1 c d"
rust.mk docker.mk rust-release.mk image.mk|image-build-test BIN_NAME=myapp REPO_ROOT=/r GIT_VERSION=v1 GIT_COMMIT=c BUILD_DATE=d|make --no-print-directory image-build-prebuilt-myapp GIT_VERSION="v1" GIT_COMMIT="c" BUILD_DATE="d"
rust.mk docker.mk rust-release.mk image.mk|image-build-test BIN_NAME=myapp REPO_ROOT=/r GIT_VERSION=v1 GIT_COMMIT=c BUILD_DATE=d|make --no-print-directory image-test-myapp GIT_VERSION="v1" GIT_COMMIT="c" BUILD_DATE="d"
rust.mk docker.mk rust-release.mk image.mk|image-test-agent-compose DOCKER_TARGETS=controller DOCKER_TARGETS+=agent DOCKER_TARGETS+=agent-compose IMAGE_NAME_agent-compose=app-ac IMAGE_BIN_agent-compose=agent REPO_ROOT=/r IMAGE_PLATFORM=linux/amd64 IMAGE_HOST_PLATFORM=linux/amd64 GIT_VERSION=v1 GIT_COMMIT=c BUILD_DATE=d|"/r/scripts/image-test.sh" --tier "full" --image "app-ac:prebuilt-linux-amd64" --platform "linux/amd64" --binary "/r/dist/agent-linux-amd64" --expect-version "v1 c d"
rust.mk docker.mk rust-release.mk image.mk|image-test-controller DOCKER_TARGETS=controller DOCKER_TARGETS+=agent IMAGE_NAME_controller=app-c REPO_ROOT=/r IMAGE_PLATFORM=linux/amd64 IMAGE_HOST_PLATFORM=linux/amd64 GIT_VERSION=v1 GIT_COMMIT=c BUILD_DATE=d|"/r/scripts/image-test.sh" --tier "full" --image "app-c:prebuilt-linux-amd64" --platform "linux/amd64" --binary "/r/dist/controller-linux-amd64" --expect-version "v1 c d"
rust.mk docker.mk rust-release.mk image.mk|image-test BIN_NAME=myapp IMAGE_PLATFORM=linux/amd64 IMAGE_HOST_PLATFORM=linux/amd64 IMAGE_TEST_FULL_EXTRA=help|if [ "full" = full ]; then make --no-print-directory help; fi
web.mk parity.mk|demo-parity WEB_DIR=web SCENARIO=a/b|cd "web" && PARITY_MATRIX="" PARITY_SCENARIOS="a/b" PARITY_DEMO_PORT="5180" PARITY_PROTO_PORT="5181" npm run parity
web.mk parity.mk|demo-parity WEB_DIR=web PARITY_DEMO_PORT=5290 PARITY_PROTO_PORT=5291|cd "web" && PARITY_MATRIX="" PARITY_SCENARIOS="" PARITY_DEMO_PORT="5290" PARITY_PROTO_PORT="5291" npm run parity
web.mk parity.mk|demo-parity-accept WEB_DIR=web|echo "demo-parity-accept: REASON= is required: say why these differences are accepted" >&2; exit 2
web.mk parity.mk|demo-parity-accept WEB_DIR=web REASON=$x|cd "web" && PARITY_MATRIX="" PARITY_SCENARIOS="" PARITY_DEMO_PORT="5180" PARITY_PROTO_PORT="5181" PARITY_BASELINE=accept npm run parity
web.mk parity.mk|demo-parity-servers WEB_DIR=web|  PARITY_DEMO_PORT="5180" PARITY_PROTO_PORT="5181" npm run parity:serve:prototype & proto=$!; \
web.mk parity.mk|demo-parity-servers WEB_DIR=web|  echo "prototype: http://127.0.0.1:5181/index.html"; \
web.mk parity.mk|demo-parity-servers WEB_DIR=web|  echo "demo:      http://127.0.0.1:5180/"; \
web.mk parity.mk|demo-parity-servers WEB_DIR=web|  PARITY_DEMO_PORT="5180" PARITY_PROTO_PORT="5181" npm run parity:serve:demo; \
web.mk parity.mk|demo-parity-servers WEB_DIR=web PARITY_DEMO_PORT=5290 PARITY_PROTO_PORT=5291|  PARITY_DEMO_PORT="5290" PARITY_PROTO_PORT="5291" npm run parity:serve:prototype & proto=$!; \
web.mk parity.mk|demo-parity-servers WEB_DIR=web PARITY_DEMO_PORT=5290 PARITY_PROTO_PORT=5291|  echo "prototype: http://127.0.0.1:5291/index.html"; \
web.mk parity.mk|demo-parity-servers WEB_DIR=web PARITY_DEMO_PORT=5290 PARITY_PROTO_PORT=5291|  echo "demo:      http://127.0.0.1:5290/"; \
web.mk parity.mk|demo-parity-servers WEB_DIR=web PARITY_DEMO_PORT=5290 PARITY_PROTO_PORT=5291|  PARITY_DEMO_PORT="5290" PARITY_PROTO_PORT="5291" npm run parity:serve:demo; \
web.mk parity.mk|demo-parity-triage WEB_DIR=web|cd "web" && node parity/triage/cli.ts status
zensical.mk|docs-build DOCS_UV_PROJECT=tools/docs|uv run --project "tools/docs" --locked zensical build -f zensical.toml --strict --clean
zensical.mk|docs-serve DOCS_UV_PROJECT=tools/docs DOCS_ADDR=127.0.0.1:8001|uv run --project "tools/docs" --locked zensical serve -f zensical.toml -a 127.0.0.1:8001
zensical.mk|docs-deps-sync DOCS_UV_PROJECT=tools/docs|uv sync --project "tools/docs" --locked
zensical.mk|docs-deps-upgrade DOCS_UV_PROJECT=tools/docs|uv lock --project "tools/docs" --upgrade
zensical.mk|docs-deps-lock DOCS_UV_PROJECT=tools/docs|uv lock --project "tools/docs"
zensical.mk|docs-deps-outdated DOCS_UV_PROJECT=tools/docs|uv lock --project "tools/docs" --upgrade --dry-run
zensical.mk|docs-deps-check-upgrade DOCS_UV_PROJECT=tools/docs|uv lock --project "tools/docs" --upgrade --dry-run
zensical.mk|docs-audit DOCS_UV_PROJECT=tools/docs|  uv tool run pip-audit==2.10.1 --require-hashes --disable-pip -r $tmp || status=$?; \
zensical.mk|docs-audit -o docs-deps-sync|venv/bin/pip-audit -r zensical-requirements.txt || status=$?; \
zensical.mk|docs-install-system-deps-macos|brew install python
mkdocs.mk|docs-audit -o docs-deps-sync|venv/bin/pip-audit -r mkdocs-requirements.txt || status=$?; \
mkdocs.mk|docs-install-system-deps-macos|brew install python cairo pango pkg-config gdk-pixbuf
meson.mk|meson-compile|meson setup _build -Dprofile=development
meson.mk|meson-test MESON_BUILD_DIR=b|meson test -C b --print-errorlogs
meson.mk|meson-run|meson devenv -C _build ./src/lumen
meson.mk|meson-install|meson install -C _build
flatpak.mk|flatpak-build|flatpak run org.flatpak.Builder --user --force-clean --disable-rofiles-fuse --ccache --install-deps-from=flathub --repo=_flatpak/repo _flatpak/build build-aux/org.example.Lumen.Devel.json
flatpak.mk|flatpak-install|flatpak run org.flatpak.Builder --user --force-clean --disable-rofiles-fuse --ccache --install-deps-from=flathub --repo=_flatpak/repo --disable-tests --install _flatpak/build build-aux/org.example.Lumen.Devel.json
flatpak.mk|flatpak-install FLATPAK_TESTS=1 FLATPAK_INSTALLATION=--system|flatpak run org.flatpak.Builder --system --force-clean --disable-rofiles-fuse --ccache --install-deps-from=flathub --repo=_flatpak/repo  --install _flatpak/build build-aux/org.example.Lumen.Devel.json
flatpak.mk|flatpak-bundle|flatpak build-bundle _flatpak/repo _flatpak/org.example.Lumen.Devel.flatpak org.example.Lumen.Devel
flatpak.mk|flatpak-lint-manifest|set -e; for manifest in build-aux/org.example.Lumen.json build-aux/org.example.Lumen.Devel.json; do \
flatpak.mk|flatpak-lint-repo FLATPAK_BUILDER_LINT=flatpak-builder-lint|flatpak-builder-lint repo _flatpak/repo
flatpak.mk|flatpak-build-stable FLATPAK_STABLE_CHECK=scripts/check.sh|scripts/check.sh _flatpak/stable-build
flatpak.mk|cargo-sources|uv run --script _flatpak/tools/flatpak-cargo-generator-41c20aa10819cdb2a4f3ca171758a96d1955c018.py Cargo.lock -o build-aux/cargo-sources.json
flatpak.mk|cargo-sources|curl -fsSL --retry 3 -o _flatpak/tools/flatpak-cargo-generator-41c20aa10819cdb2a4f3ca171758a96d1955c018.py.download https://raw.githubusercontent.com/flatpak/flatpak-builder-tools/41c20aa10819cdb2a4f3ca171758a96d1955c018/cargo/flatpak-cargo-generator.py
app-release.mk|release-version|awk '/^\[/ { in_table = ($0 == "[package]") } \
app-release.mk|release-bump VERSION=1.2.3|scripts/app-release-bump.sh "1.2.3"
app-release.mk|release FLATHUB_DIR=/f|FLATHUB="" FLATHUB_DIR="/f" scripts/release.sh "" "beta"
app-release.mk flathub.mk|release VERSION=1.2.3 FLATHUB=none FLATHUB_DIR=/f|FLATHUB="none" FLATHUB_DIR="/f" scripts/release.sh "1.2.3" "beta"
app-release.mk|release-dry-run|scripts/release.sh "" --dry-run
app-release.mk flathub.mk|flathub-pr VERSION=1.2.3 FLATHUB_BASE=master|for base in master; do \
app-release.mk flathub.mk|flathub-merge FLATHUB_DIR=/f|FLATHUB_DIR="/f" scripts/flathub-release.sh merge "beta"
app-release.mk flathub.mk|flathub-beta VERSION=1.2.3 FLATHUB_DIR=/f|FLATHUB_DIR="/f" scripts/flathub-release.sh beta "1.2.3"
app-release.mk flathub.mk|flathub-promote VERSION=1.2.3|version="1.2.3"; \
EOF
)
mkdir -p "$WORK/web" "$WORK/build-aux"
cp "$ROOT/tests/release/fixtures/lumen/build-aux/release.conf" "$WORK/build-aux/release.conf"
mkdir "$WORK/scripts"
cp "$ROOT/scripts/release-conf.sh" "$WORK/scripts/release-conf.sh"
printf '[package]\nname = "lumen"\nversion = "1.2.3"\n' >"$WORK/Cargo.toml"
touch "$WORK/Cargo.lock"
touch "$WORK/web/package.json" "$WORK/web/package-lock.json"

# rust.mk and rust-release.mk ask cargo where it writes (cargo metadata's target_directory and
# build_directory): a fake cargo answers as cargo does, from CARGO_TARGET_DIR when it has one, else
# from FAKE_TARGET_DIR (the recipes below: the relative target/), and logs each call.
mkdir -p "$WORK/bin"
cat >"$WORK/bin/cargo" <<'CARGO'
#!/usr/bin/env bash
[[ "$1 $2 $3 $4" == "metadata --format-version 1 --no-deps" ]] || exit 2
echo call >>"$CARGO_CALLS"
target=${CARGO_TARGET_DIR:-$FAKE_TARGET_DIR}
printf '{"packages":[],"target_directory":"%s",%s"version":1,"workspace_root":"/w","metadata":%s}\n' \
	"$target" "${FAKE_BUILD_DIR:+\"build_directory\":\"$FAKE_BUILD_DIR\",}" "${FAKE_METADATA:-null}"
CARGO
chmod +x "$WORK/bin/cargo"
export CARGO_CALLS="$WORK/cargo-calls"

while IFS='|' read -r name args expected; do
	# Word splitting of $name is intended: it lists the snippets to include.
	# shellcheck disable=SC2086
	includes=$(for n in $name; do printf 'include %s/.mk/%s\n' "$ROOT" "$n"; done)
	cat >"$WORK/Makefile" <<MAKEFILE
REPO_ROOT := $WORK
include $ROOT/.mk/help.mk
$includes
MAKEFILE
	# Word splitting of $args is intended: it holds a target and variable assignments.
	# shellcheck disable=SC2086
	if ! out=$(PATH="$WORK/bin:$PATH" FAKE_TARGET_DIR=target CARGO_CALLS=/dev/null \
		make --no-print-directory -n -C "$WORK" $args 2>&1); then
		echo "FAIL - $name: make -n $args failed"
		while IFS= read -r line; do printf '       %s\n' "$line"; done <<<"$out"
		fail=1
		continue
	fi
	if ! grep -qxF -- "$expected" <<<"$out"; then
		echo "FAIL - $name: make -n $args does not run: $expected"
		while IFS= read -r line; do printf '       %s\n' "$line"; done <<<"$out"
		fail=1
		continue
	fi
	echo "ok   - $name: make $args"
done <<<"$RECIPES"

# With no VERSION the Flathub targets take the one the tree carries; make -n does not show it, since
# the make that reads it inherits the flag.
mkdir -p "$WORK/scripts"
printf '#!/usr/bin/env bash\necho "flathub $*"\n' >"$WORK/scripts/flathub-release.sh"
chmod +x "$WORK/scripts/flathub-release.sh"
printf 'REPO_ROOT := %s\ninclude %s/.mk/app-release.mk\ninclude %s/.mk/flathub.mk\n' "$WORK" "$ROOT" "$ROOT" >"$WORK/Makefile"
for expected in "flathub-pr:pr 1.2.3 beta" "flathub-beta:beta 1.2.3" "flathub-promote:pr 1.2.3 master"; do
	if out=$(make -s --no-print-directory -C "$WORK" "${expected%%:*}" 2>&1) && [[ $out == "flathub ${expected#*:}" ]]; then
		echo "ok   - flathub.mk: ${expected%%:*} takes the version of Cargo.toml"
	else
		echo "FAIL - flathub.mk: ${expected%%:*} without VERSION ran: $out"
		fail=1
	fi
done

# FLATHUB_BASE for one run, from the environment, whichever snippet reads release.conf first.
for snippets in "flathub" "meson flathub"; do
	# Word splitting is intended: the snippets to include.
	# shellcheck disable=SC2086
	{ echo "REPO_ROOT := $WORK" && printf "include $ROOT/.mk/%s.mk\n" $snippets; } >"$WORK/Makefile"
	if out=$(FLATHUB_BASE=master make -s --no-print-directory -C "$WORK" flathub-merge 2>&1) && [[ $out == "flathub merge master" ]]; then
		echo "ok   - $snippets: FLATHUB_BASE from the environment wins over release.conf"
	else
		echo "FAIL - $snippets: FLATHUB_BASE=master in the environment ran: $out"
		fail=1
	fi
done

# What the scripts refuse in build-aux/release.conf, make refuses too.
for snippet in app-release flathub flatpak meson; do
	# shellcheck disable=SC2016 # make expands it.
	printf 'REPO_ROOT := %s\ninclude %s/.mk/%s.mk\nprobe:\n\t@echo $(MODULE)\n' "$WORK" "$ROOT" "$snippet" >"$WORK/Makefile"
	cp "$ROOT/tests/release/fixtures/lumen/build-aux/release.conf" "$WORK/build-aux/release.conf"
	out=$(make -s --no-print-directory -C "$WORK" probe 2>&1) || true
	echo MODULE=other >>"$WORK/build-aux/release.conf"
	if [[ $out == lumen ]] && ! out=$(make -s --no-print-directory -C "$WORK" probe 2>&1) &&
		grep -q 'MODULE is set twice' <<<"$out"; then
		echo "ok   - $snippet.mk: a release.conf the scripts refuse stops make"
	else
		echo "FAIL - $snippet.mk: a release.conf the scripts refuse was taken: $out"
		fail=1
	fi
done
# Without their reader, no key is taken unchecked: not a key it needs, nor one no reader would accept.
rm "$WORK/scripts/release-conf.sh"
echo MK_PLANTED=taken >>"$WORK/build-aux/release.conf"
for snippet in app-release flathub flatpak meson; do
	# shellcheck disable=SC2016 # make expands it.
	printf 'REPO_ROOT := %s\ninclude %s/.mk/%s.mk\nprobe:\n\t@echo "[$(MODULE)$(MK_PLANTED)]"\n' "$WORK" "$ROOT" "$snippet" >"$WORK/Makefile"
	if out=$(make -s --no-print-directory -C "$WORK" probe 2>&1) && [[ $out == '[]' ]]; then
		echo "ok   - $snippet.mk: nothing of an unchecked release.conf is taken"
	else
		echo "FAIL - $snippet.mk: an unchecked release.conf was taken: $out"
		fail=1
	fi
done
printf 'REPO_ROOT := %s\ninclude %s/.mk/meson.mk\n' "$WORK" "$ROOT" >"$WORK/Makefile"
if make --no-print-directory -n -C "$WORK" meson-compile >/dev/null 2>&1 &&
	! out=$(make --no-print-directory -n -C "$WORK" meson-run 2>&1) &&
	grep -q 'add release-conf.sh to MK_COMMON_SCRIPTS' <<<"$out"; then
	echo "ok   - meson.mk: a release.conf nothing can check is not read"
else
	echo "FAIL - meson.mk: a release.conf nothing can check was read: $out"
	fail=1
fi

# Without build-aux/release.conf, only what needs a key of it fails, and says which.
rm "$WORK/build-aux/release.conf"
printf 'REPO_ROOT := %s\ninclude %s/.mk/meson.mk\n' "$WORK" "$ROOT" >"$WORK/Makefile"
if make --no-print-directory -n -C "$WORK" meson-compile >/dev/null 2>&1 &&
	! out=$(make --no-print-directory -n -C "$WORK" meson-run 2>&1) &&
	grep -q 'build-aux/release.conf does not set MODULE' <<<"$out"; then
	echo "ok   - meson.mk: only a target that needs a key asks for release.conf"
else
	echo "FAIL - meson.mk: a missing release.conf is not reported as it should be"
	fail=1
fi

# rust-deny-shipped for real, against a fake cargo that answers the metadata read, logs every
# deny call's arguments to DENY_CALLS and exits with the next status in FAKE_DENY_STATUS (0 when
# the list runs out): the list's order, the arguments, and the stop at the first failure.
mkdir -p "$WORK/deny-bin"
cat >"$WORK/deny-bin/cargo" <<'CARGO'
#!/usr/bin/env bash
if [[ "$1" == metadata ]]; then
	printf '{"packages":[],"target_directory":"target","version":1,"workspace_root":"/w","metadata":null}\n'
	exit 0
fi
[[ "$1" == deny ]] || exit 2
echo "$*" >>"$DENY_CALLS"
calls=$(wc -l <"$DENY_CALLS")
read -r -a statuses <<<"${FAKE_DENY_STATUS:-}"
exit "${statuses[calls - 1]:-0}"
CARGO
chmod +x "$WORK/deny-bin/cargo"
cat >"$WORK/Makefile" <<MAKEFILE
REPO_ROOT := $WORK
include $ROOT/.mk/help.mk
include $ROOT/.mk/rust.mk
MAKEFILE
deny_shipped() {
	: >"$WORK/deny-calls"
	PATH="$WORK/deny-bin:$PATH" DENY_CALLS="$WORK/deny-calls" FAKE_DENY_STATUS="$1" \
		make --no-print-directory -s -C "$WORK" rust-deny-shipped "RUST_DENY_SHIPPED=$2" 2>&1
}
two_pairs="crates/a/Cargo.toml:deny-a.toml crates/b/Cargo.toml:deny-b.toml"
expected_two="deny --locked --manifest-path crates/a/Cargo.toml --config deny-a.toml check bans
deny --locked --manifest-path crates/b/Cargo.toml --config deny-b.toml check bans"
if out=$(deny_shipped "" "") || ! grep -q 'RUST_DENY_SHIPPED is empty' <<<"$out" ||
	[[ -s "$WORK/deny-calls" ]]; then
	echo "FAIL - rust.mk: an empty RUST_DENY_SHIPPED does not stop before cargo"
	while IFS= read -r line; do printf '       %s\n' "$line"; done <<<"$out"
	fail=1
else
	echo "ok   - rust.mk: an empty RUST_DENY_SHIPPED stops, naming it, and runs no cargo"
fi
if out=$(deny_shipped "" "Cargo.toml crates/a/Cargo.toml:deny-a.toml") ||
	! grep -q 'not <manifest>:<config>: Cargo.toml' <<<"$out" || [[ -s "$WORK/deny-calls" ]]; then
	echo "FAIL - rust.mk: a pair without its config does not stop before cargo"
	while IFS= read -r line; do printf '       %s\n' "$line"; done <<<"$out"
	fail=1
else
	echo "ok   - rust.mk: a pair without its config stops, naming it, and runs no cargo"
fi
if ! out=$(deny_shipped "0 0" "$two_pairs") || [[ $(<"$WORK/deny-calls") != "$expected_two" ]]; then
	echo "FAIL - rust.mk: rust-deny-shipped does not check both pairs in order and pass"
	while IFS= read -r line; do printf '       %s\n' "$line"; done <<<"$out$(cat "$WORK/deny-calls")"
	fail=1
else
	echo "ok   - rust.mk: rust-deny-shipped checks each pair's bans in order and passes"
fi
if out=$(deny_shipped "1 0" "$two_pairs") ||
	[[ $(<"$WORK/deny-calls") != "deny --locked --manifest-path crates/a/Cargo.toml --config deny-a.toml check bans" ]]; then
	echo "FAIL - rust.mk: a failing first pair does not stop rust-deny-shipped"
	while IFS= read -r line; do printf '       %s\n' "$line"; done <<<"$out$(cat "$WORK/deny-calls")"
	fail=1
else
	echo "ok   - rust.mk: a failing first pair fails rust-deny-shipped and the second never runs"
fi

# rust-deny for real, against the same fake cargo: the --locked a consumer gives is dropped after
# the shell has parsed the arguments, quoted or not, and cargo-deny sees exactly one.
rust_deny() {
	: >"$WORK/deny-calls"
	PATH="$WORK/deny-bin:$PATH" DENY_CALLS="$WORK/deny-calls" \
		make --no-print-directory -s -C "$WORK" rust-deny "RUST_DENY_ARGS=$1" 2>&1
}
for args in '--workspace' '--workspace --locked' '--workspace "--locked"' "--locked --workspace '--locked'"; do
	if ! out=$(rust_deny "$args") || [[ $(<"$WORK/deny-calls") != "deny --locked --workspace check" ]]; then
		echo "FAIL - rust.mk: rust-deny with RUST_DENY_ARGS=$args does not pass exactly one --locked"
		while IFS= read -r line; do printf '       %s\n' "$line"; done <<<"$out$(cat "$WORK/deny-calls")"
		fail=1
	else
		echo "ok   - rust.mk: rust-deny with RUST_DENY_ARGS=$args passes exactly one --locked"
	fi
done

# rust-deny-offline for real, against the same fake cargo: cargo-deny sees exactly one --frozen
# (never --locked or --offline beside it, which it would refuse or repeat), every other argument
# kept in order, and only the three offline checks.
rust_deny_offline() {
	: >"$WORK/deny-calls"
	PATH="$WORK/deny-bin:$PATH" DENY_CALLS="$WORK/deny-calls" \
		make --no-print-directory -s -C "$WORK" rust-deny-offline "RUST_DENY_ARGS=$1" 2>&1
}
for args in '--workspace' '--workspace --locked' '--offline --workspace "--frozen"' "--frozen --workspace --exclude-dev '--locked'"; do
	expected="deny --frozen --workspace check bans licenses sources"
	[[ "$args" == *--exclude-dev* ]] && expected="deny --frozen --workspace --exclude-dev check bans licenses sources"
	if ! out=$(rust_deny_offline "$args") || [[ $(<"$WORK/deny-calls") != "$expected" ]]; then
		echo "FAIL - rust.mk: rust-deny-offline with RUST_DENY_ARGS=$args does not run: $expected"
		while IFS= read -r line; do printf '       %s\n' "$line"; done <<<"$out$(cat "$WORK/deny-calls")"
		fail=1
	else
		echo "ok   - rust.mk: rust-deny-offline with RUST_DENY_ARGS=$args passes one --frozen and no advisories"
	fi
done
# A file named after the target must not stand in for it: the target is phony.
touch "$WORK/rust-deny-offline"
if ! out=$(rust_deny_offline '--workspace') || [[ ! -s "$WORK/deny-calls" ]]; then
	echo "FAIL - rust.mk: a file named rust-deny-offline stops the target from running"
	fail=1
else
	echo "ok   - rust.mk: rust-deny-offline runs even with a file of its name (phony)"
fi
rm -f "$WORK/rust-deny-offline"

# rust-release-darwin-binaries for real, against a fake uname that answers FAKE_UNAME and a fake
# cargo that logs each call's arguments to DARWIN_CALLS (a metadata read fails, after the log)
# and writes the binaries a build names: the
# refusals (an empty list, a platform that is not darwin/<arch>, a host that is not macOS) run no
# cargo, and on macOS each binary is built and copied to its asset.
mkdir -p "$WORK/darwin-bin"
cat >"$WORK/darwin-bin/uname" <<'UNAME'
#!/usr/bin/env bash
[[ "$*" == -s ]] || exit 2
echo "$FAKE_UNAME"
UNAME
cat >"$WORK/darwin-bin/cargo" <<'CARGO'
#!/usr/bin/env bash
if [[ "$1" != build ]]; then
	echo "$*" >>"$DARWIN_CALLS"
	exit 2
fi
echo "ZERO_AR_DATE=${ZERO_AR_DATE:-} $*" >>"$DARWIN_CALLS"
bins=()
while (($#)); do
	case $1 in
	--target) target=$2; shift ;;
	--bin) bins+=("$2"); shift ;;
	esac
	shift
done
mkdir -p "$DARWIN_TARGET/$target/release"
for bin in "${bins[@]}"; do echo "$target $bin" >"$DARWIN_TARGET/$target/release/$bin"; done
CARGO
chmod +x "$WORK/darwin-bin/uname" "$WORK/darwin-bin/cargo"
cat >"$WORK/Makefile" <<MAKEFILE
REPO_ROOT := $WORK
include $ROOT/.mk/help.mk
include $ROOT/.mk/rust.mk
include $ROOT/.mk/rust-release.mk
MAKEFILE
# darwin_run <uname> [make arguments...]
darwin_run() {
	local host=$1
	shift
	rm -rf "$WORK/darwin-target" "$WORK/darwin-dist"
	: >"$WORK/darwin-calls"
	PATH="$WORK/darwin-bin:$PATH" FAKE_UNAME="$host" DARWIN_CALLS="$WORK/darwin-calls" \
		DARWIN_TARGET="$WORK/darwin-target" make --no-print-directory -s -C "$WORK" \
		rust-release-darwin-binaries RUST_RELEASE_RUSTFLAGS=F RUST_RELEASE_TARGET_DIR="$WORK/darwin-target" \
		RUST_RELEASE_DIR="$WORK/darwin-dist" "$@" 2>&1
}
# darwin_refuses <description> <message> <uname> [make arguments...]
darwin_refuses() {
	local description=$1 message=$2 out
	shift 2
	if out=$(darwin_run "$@") || ! grep -qF -- "$message" <<<"$out" || [[ -s "$WORK/darwin-calls" ]]; then
		echo "FAIL - rust-release.mk: $description does not stop before cargo"
		while IFS= read -r line; do printf '       %s\n' "$line"; done <<<"$out"
		fail=1
	else
		echo "ok   - rust-release.mk: $description stops, naming why, and runs no cargo"
	fi
}
darwin_refuses "rust-release-darwin-binaries by default" "RUST_RELEASE_DARWIN_PLATFORMS is empty" Darwin
darwin_refuses "a platform that is not darwin/<arch>" "not darwin/<arch>: linux/amd64" Darwin \
	"RUST_RELEASE_DARWIN_PLATFORMS=darwin/arm64 linux/amd64"
darwin_refuses "a host that is not macOS" "needs a macOS host (this is Linux)" Linux \
	RUST_RELEASE_DARWIN_PLATFORMS=darwin/arm64
# The same refusals with the default remaps and target directory, which ask cargo metadata: the
# refusal comes before the build recipe is expanded, so cargo is not asked anything.
# darwin_refuses_defaults <description> <message> <uname> [make arguments...]
darwin_refuses_defaults() {
	local description=$1 message=$2 host=$3 out
	shift 3
	: >"$WORK/darwin-calls"
	if out=$(PATH="$WORK/darwin-bin:$PATH" FAKE_UNAME="$host" DARWIN_CALLS="$WORK/darwin-calls" \
		make --no-print-directory -s -C "$WORK" rust-release-darwin-binaries "$@" 2>&1) ||
		! grep -qF -- "$message" <<<"$out" || [[ -s "$WORK/darwin-calls" ]]; then
		echo "FAIL - rust-release.mk: $description with the default remaps does not stop before cargo"
		while IFS= read -r line; do printf '       %s\n' "$line"; done <<<"$out$(cat "$WORK/darwin-calls")"
		fail=1
	else
		echo "ok   - rust-release.mk: $description with the default remaps stops before cargo"
	fi
}
darwin_refuses_defaults "a host that is not macOS" "needs a macOS host (this is Linux)" Linux \
	RUST_RELEASE_DARWIN_PLATFORMS=darwin/arm64
darwin_refuses_defaults "a platform that is not darwin/<arch>" "not darwin/<arch>: linux/amd64" Darwin \
	"RUST_RELEASE_DARWIN_PLATFORMS=darwin/arm64 linux/amd64"
darwin_refuses_defaults "a host that is not macOS, under -j2 with a cargo prerequisite," \
	"needs a macOS host (this is Linux)" Linux -j2 RUST_RELEASE_PREREQS=rust-build \
	RUST_RELEASE_DARWIN_PLATFORMS=darwin/arm64
# A consumer that sets the list for this target only, as a target-specific variable: the build in
# its own make run still sees it.
mkdir -p "$WORK/ts"
cat >"$WORK/ts/Makefile" <<MAKEFILE
REPO_ROOT := $WORK/ts
include $ROOT/.mk/help.mk
include $ROOT/.mk/rust.mk
include $ROOT/.mk/rust-release.mk
rust-release-darwin-binaries: RUST_RELEASE_DARWIN_PLATFORMS = darwin/arm64
rust-release-darwin-binaries: RUST_RELEASE_BINS = agent
MAKEFILE
rm -rf "$WORK/darwin-target" "$WORK/darwin-dist"
: >"$WORK/darwin-calls"
if ! out=$(PATH="$WORK/darwin-bin:$PATH" FAKE_UNAME=Darwin DARWIN_CALLS="$WORK/darwin-calls" \
	DARWIN_TARGET="$WORK/darwin-target" make --no-print-directory -s -C "$WORK/ts" \
	rust-release-darwin-binaries RUST_RELEASE_RUSTFLAGS=F RUST_RELEASE_TARGET_DIR="$WORK/darwin-target" \
	RUST_RELEASE_DIR="$WORK/darwin-dist" 2>&1) ||
	[[ $(<"$WORK/darwin-dist/agent-darwin-arm64") != "aarch64-apple-darwin agent" ]]; then
	echo "FAIL - rust-release.mk: a target-specific RUST_RELEASE_DARWIN_PLATFORMS does not reach the build"
	while IFS= read -r line; do printf '       %s\n' "$line"; done <<<"$out$(cat "$WORK/darwin-calls")"
	fail=1
else
	echo "ok   - rust-release.mk: a target-specific RUST_RELEASE_DARWIN_PLATFORMS reaches the build"
fi
expected_darwin="ZERO_AR_DATE=1 build --release --locked --target aarch64-apple-darwin --bin controller --bin agent
ZERO_AR_DATE=1 build --release --locked --target x86_64-apple-darwin --bin controller --bin agent"
if ! out=$(darwin_run Darwin "RUST_RELEASE_DARWIN_PLATFORMS=darwin/arm64 darwin/amd64" \
	"RUST_RELEASE_BINS=controller agent") || [[ $(grep -v '^metadata ' "$WORK/darwin-calls") != "$expected_darwin" ]] ||
	[[ $(<"$WORK/darwin-dist/agent-darwin-amd64") != "x86_64-apple-darwin agent" ]] ||
	[[ $(<"$WORK/darwin-dist/controller-darwin-arm64") != "aarch64-apple-darwin controller" ]]; then
	echo "FAIL - rust-release.mk: rust-release-darwin-binaries does not build and copy every binary on macOS"
	while IFS= read -r line; do printf '       %s\n' "$line"; done <<<"$out$(cat "$WORK/darwin-calls")"
	fail=1
else
	echo "ok   - rust-release.mk: rust-release-darwin-binaries builds each platform and copies every binary on macOS"
fi

# The default BUILD_DATE is read once per make run: a fake date that answers a new value on each
# call, and every date a dry run stamps must be one value. go.mk and rust.mk alone and together, in
# either order, and image.mk's images of one run. A consumer's own date, a target-specific one
# per image included, and the command line's and the environment's still win.
mkdir -p "$WORK/date-bin"
cat >"$WORK/date-bin/date" <<'DATE'
#!/usr/bin/env bash
n=$(($(cat "$DATE_COUNT" 2>/dev/null || echo 0) + 1))
echo "$n" >"$DATE_COUNT"
echo "date-$n"
DATE
chmod +x "$WORK/date-bin/date"
# date_makefile <lines before the includes> <snippets> <lines after them>
date_makefile() {
	local includes
	includes=$(for n in $2; do printf 'include %s/.mk/%s\n' "$ROOT" "$n"; done)
	printf 'REPO_ROOT := %s\n%s\ninclude %s/.mk/help.mk\n%s\n%s\n' "$WORK" "$1" "$ROOT" "$includes" "$3" \
		>"$WORK/Makefile"
}
# date_run [make arguments...]: the dry run's output, with the fake date first in PATH.
date_run() {
	: >"$WORK/date-count"
	PATH="$WORK/date-bin:$WORK/bin:$PATH" DATE_COUNT="$WORK/date-count" FAKE_TARGET_DIR=target \
		CARGO_CALLS=/dev/null make --no-print-directory -n -C "$WORK" "$@" 2>&1
}
# date_check <description> <want: clock for one value of the fake date, else the exact date>
# <output>: every date the output stamps (-X main.date=, <prefix>_DATE= and BUILD_DATE=) is that
# one value.
date_check() {
	local description=$1 want=$2 output=$3 got ok=0
	got=$(grep -oE '(main\.date=|_DATE=")[^" ]*' <<<"$output" | sed -E 's/^(main\.date=|_DATE=")//' | sort -u)
	if [[ $want == clock ]]; then
		[[ $got =~ ^date-[0-9]+$ ]] && ok=1
	else
		[[ $got == "$want" ]] && ok=1
	fi
	if ((ok)); then
		echo "ok   - $description"
	else
		echo "FAIL - $description: want $want, got: $(tr '\n' ' ' <<<"$got")"
		while IFS= read -r line; do printf '       %s\n' "$line"; done <<<"$output"
		fail=1
	fi
}
date_makefile "" go.mk ""
date_check "go.mk: two binaries of one run stamp one default date" clock \
	"$(date_run go-build GO_BINARIES="a b")"
date_makefile "" rust.mk ""
date_check "rust.mk: rust-build and rust-dist of one run stamp one default date" clock \
	"$(date_run rust-build rust-dist RUST_STAMP_PREFIX=P)"
date_makefile "" "go.mk rust.mk" ""
date_check "go.mk then rust.mk: go-build and rust-dist stamp one default date" clock \
	"$(date_run go-build rust-dist RUST_STAMP_PREFIX=P)"
date_makefile "" "rust.mk go.mk" ""
date_check "rust.mk then go.mk: go-build and rust-dist stamp one default date" clock \
	"$(date_run go-build rust-dist RUST_STAMP_PREFIX=P)"
image_snippets="rust.mk docker.mk rust-release.mk image.mk"
image_args=(image-build-test "DOCKER_TARGETS=a b" IMAGE_HOST_PLATFORM=linux/amd64 IMAGE_PLATFORM=linux/amd64)
date_makefile "" "$image_snippets" ""
date_check "image.mk: every image of one run gets one default date" clock "$(date_run "${image_args[@]}")"
date_makefile "" "$image_snippets" "image-build-test-a: BUILD_DATE := stamp-a
image-build-test-b: BUILD_DATE := stamp-b"
out=$(date_run "${image_args[@]}")
date_check "image.mk: a target-specific BUILD_DATE reaches image a's build and test" stamp-a \
	"$(grep -E 'image-(build-prebuilt|test)-a ' <<<"$out")"
date_check "image.mk: a target-specific BUILD_DATE reaches image b's build and test" stamp-b \
	"$(grep -E 'image-(build-prebuilt|test)-b ' <<<"$out")"
for mk in go.mk rust.mk; do
	if [[ $mk == go.mk ]]; then goal=(go-build); else goal=(rust-build RUST_STAMP_PREFIX=P); fi
	# shellcheck disable=SC2016 # a make expression, for make to expand
	date_makefile 'BUILD_DATE ?= $(PROJECT_DATE)' "$mk" "PROJECT_DATE := 2000-01-01T00:00:00Z"
	date_check "$mk: a consumer's recursive BUILD_DATE is expanded when used" 2000-01-01T00:00:00Z \
		"$(date_run "${goal[@]}")"
	date_makefile "" "$mk" ""
	date_check "$mk: BUILD_DATE on the command line wins" x "$(date_run "${goal[@]}" BUILD_DATE=x)"
	date_check "$mk: BUILD_DATE in the environment wins" x "$(BUILD_DATE=x date_run "${goal[@]}")"
done

# Run password generation too: a malformed tr range can fail while the recipe's
# final echo still makes make succeed. Check stderr, length and allowed bytes.
# SIGPIPE is ignored, as on a GitHub Actions runner, where a writer whose reader
# exits early prints "write error: Broken pipe" instead of dying quietly.
if ! out=$(
	trap '' PIPE
	make --no-print-directory -s -f "$ROOT/.mk/password.mk" password 2>"$WORK/password.err"
) ||
	[[ -s "$WORK/password.err" ]]; then
	echo "FAIL - password.mk: password generation failed or wrote stderr"
	fail=1
else
	password=${out#*$'\n'}
	if [[ ${#password} -ne 99 || $password == *[!a-zA-Z0-9_.+=,-]* ]]; then
		echo "FAIL - password.mk: expected 99 PostgreSQL-compatible characters"
		fail=1
	else
		echo "ok   - password.mk: generates 99 PostgreSQL-compatible characters"
	fi
fi

# parity.mk without web.mk: a parity goal stops and names web.mk, rather than
# running npm with no WEB_DIR.
cat >"$WORK/Makefile" <<MAKEFILE
REPO_ROOT := $WORK
include $ROOT/.mk/help.mk
include $ROOT/.mk/parity.mk
MAKEFILE
if out=$(make --no-print-directory -n -C "$WORK" demo-parity 2>&1) ||
	! grep -q 'parity.mk needs web.mk' <<<"$out"; then
	echo "FAIL - parity.mk: a parity goal without web.mk does not stop"
	while IFS= read -r line; do printf '       %s\n' "$line"; done <<<"$out"
	fail=1
else
	echo "ok   - parity.mk: a parity goal without web.mk stops"
fi

# parity.mk with PARITY_TRIAGE=0: a web app with no triage helper gets no demo-parity-triage.
cat >"$WORK/Makefile" <<MAKEFILE
REPO_ROOT := $WORK
WEB_DIR := web
PARITY_TRIAGE := 0
include $ROOT/.mk/help.mk
include $ROOT/.mk/web.mk
include $ROOT/.mk/parity.mk
MAKEFILE
if out=$(LC_ALL=C make --no-print-directory -n -C "$WORK" demo-parity-triage 2>&1) ||
	! grep -q 'No rule to make target' <<<"$out"; then
	echo "FAIL - parity.mk: PARITY_TRIAGE=0 still defines demo-parity-triage"
	while IFS= read -r line; do printf '       %s\n' "$line"; done <<<"$out"
	fail=1
else
	echo "ok   - parity.mk: PARITY_TRIAGE=0 leaves demo-parity-triage undefined"
fi
if out=$(make --no-print-directory -C "$WORK" help 2>&1) && ! grep -q 'demo-parity-triage' <<<"$out" &&
	grep -q 'demo-parity-servers' <<<"$out"; then
	echo "ok   - parity.mk: PARITY_TRIAGE=0 leaves demo-parity-triage out of help"
else
	echo "FAIL - parity.mk: PARITY_TRIAGE=0 still lists demo-parity-triage in help"
	while IFS= read -r line; do printf '       %s\n' "$line"; done <<<"$out"
	fail=1
fi
# A HELP_HIDDEN on the command line adds to the snippet's own exclusions, never replaces them.
if out=$(make --no-print-directory -C "$WORK" help HELP_HIDDEN=demo-parity-report 2>&1) &&
	! grep -q 'demo-parity-triage' <<<"$out" && ! grep -q 'demo-parity-report' <<<"$out" &&
	grep -q 'demo-parity-servers' <<<"$out"; then
	echo "ok   - help.mk: a command-line HELP_HIDDEN keeps a snippet's hidden targets"
else
	echo "FAIL - help.mk: a command-line HELP_HIDDEN drops a snippet's hidden targets"
	while IFS= read -r line; do printf '       %s\n' "$line"; done <<<"$out"
	fail=1
fi
sed '/^PARITY_TRIAGE := 0$/d' "$WORK/Makefile" >"$WORK/Makefile.tmp"
mv "$WORK/Makefile.tmp" "$WORK/Makefile"
if out=$(make --no-print-directory -C "$WORK" help 2>&1) && grep -q 'demo-parity-triage' <<<"$out"; then
	echo "ok   - parity.mk: help lists demo-parity-triage by default"
else
	echo "FAIL - parity.mk: help leaves demo-parity-triage out by default"
	while IFS= read -r line; do printf '       %s\n' "$line"; done <<<"$out"
	fail=1
fi

# help.mk prints a description whole, colons included, and one without a colon as it always did.
cat >"$WORK/Makefile" <<'MAKEFILE'
include $(ROOT)/.mk/help.mk
.PHONY: plain one-colon colons
plain: ## Show the plain description
one-colon: ## Verify everything: offline
colons: ## Run it: once, twice: thrice (no advisories; offline: fetch first)
MAKEFILE
expected=$(printf '\nTargets:\n'
	printf '  \033[36m%-24s\033[0m %s\n' colons ' Run it: once, twice: thrice (no advisories; offline: fetch first)'
	printf '  \033[36m%-24s\033[0m %s\n' help ' Show this help and usage'
	printf '  \033[36m%-24s\033[0m %s\n' one-colon ' Verify everything: offline'
	printf '  \033[36m%-24s\033[0m %s\n' plain ' Show the plain description')
if out=$(LC_ALL=C make --no-print-directory -C "$WORK" help ROOT="$ROOT" 2>&1) && [[ $out == "$expected" ]]; then
	echo "ok   - help.mk: help prints a description whole, colons included"
else
	echo "FAIL - help.mk: help cuts a description or changes its format"
	while IFS= read -r line; do printf '       %s\n' "$line"; done <<<"$out"
	fail=1
fi

# rust-release.mk without rust.mk: make stops at the include and names rust.mk, rather than
# building with an empty CARGO and BIN_NAME.
cat >"$WORK/Makefile" <<MAKEFILE
REPO_ROOT := $WORK
include $ROOT/.mk/help.mk
include $ROOT/.mk/rust-release.mk
MAKEFILE
if out=$(make --no-print-directory -n -C "$WORK" rust-release-binaries 2>&1) ||
	! grep -q 'rust-release.mk needs rust.mk' <<<"$out"; then
	echo "FAIL - rust-release.mk: including it without rust.mk does not stop"
	while IFS= read -r line; do printf '       %s\n' "$line"; done <<<"$out"
	fail=1
else
	echo "ok   - rust-release.mk: including it without rust.mk stops"
fi

# An empty RUST_RELEASE_BINS stops make, rather than checksumming stdin.
cat >"$WORK/Makefile" <<MAKEFILE
REPO_ROOT := $WORK
include $ROOT/.mk/help.mk
include $ROOT/.mk/rust.mk
include $ROOT/.mk/rust-release.mk
MAKEFILE
if out=$(make --no-print-directory -n -C "$WORK" rust-release-checksums RUST_RELEASE_BINS= 2>&1) ||
	! grep -q 'RUST_RELEASE_BINS is empty' <<<"$out"; then
	echo "FAIL - rust-release.mk: an empty RUST_RELEASE_BINS does not stop"
	while IFS= read -r line; do printf '       %s\n' "$line"; done <<<"$out"
	fail=1
else
	echo "ok   - rust-release.mk: an empty RUST_RELEASE_BINS stops"
fi

# image.mk without docker.mk or rust-release.mk stops and names what is missing, and the full tier
# is refused off the host's platform.
for missing in docker.mk rust-release.mk; do
	includes=$(for n in rust.mk docker.mk rust-release.mk; do
		[[ $n == "$missing" ]] || printf 'include %s/.mk/%s\n' "$ROOT" "$n"
	done)
	cat >"$WORK/Makefile" <<MAKEFILE
REPO_ROOT := $WORK
include $ROOT/.mk/help.mk
$includes
include $ROOT/.mk/image.mk
MAKEFILE
	if out=$(make --no-print-directory -n -C "$WORK" image-test 2>&1) ||
		! grep -q "image.mk needs $missing" <<<"$out"; then
		echo "FAIL - image.mk: including it without $missing does not stop"
		while IFS= read -r line; do printf '       %s\n' "$line"; done <<<"$out"
		fail=1
	else
		echo "ok   - image.mk: including it without $missing stops"
	fi
done
cat >"$WORK/Makefile" <<MAKEFILE
REPO_ROOT := $WORK
include $ROOT/.mk/help.mk
include $ROOT/.mk/rust.mk
include $ROOT/.mk/docker.mk
include $ROOT/.mk/rust-release.mk
include $ROOT/.mk/image.mk
MAKEFILE
if out=$(make --no-print-directory -C "$WORK" image-test IMAGE_TEST_TIER=full \
	IMAGE_HOST_PLATFORM=linux/amd64 IMAGE_PLATFORM=linux/arm64 2>&1) ||
	! grep -q "the full tier runs on the host's platform (linux/amd64), not linux/arm64" <<<"$out"; then
	echo "FAIL - image.mk: the full tier off the host's platform is not refused"
	while IFS= read -r line; do printf '       %s\n' "$line"; done <<<"$out"
	fail=1
else
	echo "ok   - image.mk: the full tier off the host's platform is refused"
fi
for target in image-build-prebuilt image-test image-build-test; do
	if out=$(make --no-print-directory -C "$WORK" "$target" DOCKER_TARGETS= 2>&1) ||
		! grep -q "DOCKER_TARGETS is empty; image gates require an image" <<<"$out"; then
		echo "FAIL - image.mk: $target with an empty DOCKER_TARGETS does not stop"
		while IFS= read -r line; do printf '       %s\n' "$line"; done <<<"$out"
		fail=1
	else
		echo "ok   - image.mk: $target with an empty DOCKER_TARGETS stops"
	fi
done

# web.mk's WEB_DIST_SYNC_DIR, run for real (make -n cannot see where the build writes): a fake npm
# that, like npm and vite, resolves the build's --outDir against --prefix. A second build of the
# same app leaves the synced files' modification times alone, a changed file is updated, a file the
# build no longer makes is deleted, and nothing lands under WEB_DIR/WEB_DIR. Once with WEB_DIR
# relative to the consumer's directory and once absolute.
cat >"$WORK/bin/npm" <<'NPM'
#!/usr/bin/env bash
set -euo pipefail
[[ $1 == --prefix ]] || exit 2
cd "$2"
shift 2
[[ $1 == ci ]] && exit 0
[[ "$1 $2 $3 $4" == "run build -- --outDir" ]] || exit 2
out=$5
rm -rf "$out"
mkdir -p "$out"
cp -R "$APP_SRC/." "$out/"
NPM
chmod +x "$WORK/bin/npm"

# rust-release.mk asks cargo where it writes (cargo metadata's target_directory and
# build_directory), so a CARGO_TARGET_DIR, a build.target-dir or a build.build-dir is copied from
# or remapped, not <repo>/target: the fake cargo above answers the metadata. A directory outside
# the checkout is remapped to /src/target after the fixed remaps, which come again after it when
# inside it (rustc applies the last match), and so is another one inside the checkout; the
# checkout's target/ is not (it is /src/target already). An older cargo without build_directory
# stands for both; a cargo that cannot answer stops make.
cat >"$WORK/Makefile" <<MAKEFILE
REPO_ROOT := $WORK
include $ROOT/.mk/help.mk
include $ROOT/.mk/rust.mk
include $ROOT/.mk/rust-release.mk
MAKEFILE
# release_dry_run <target directory> <build directory, empty for none> [make arguments...]
release_dry_run() {
	local target=$1 build=$2
	shift 2
	: >"$CARGO_CALLS"
	FAKE_TARGET_DIR=$target FAKE_BUILD_DIR=$build make --no-print-directory -n -C "$WORK" \
		rust-release-binaries BIN_NAME=myapp RUST_RELEASE_PLATFORMS=linux/amd64 \
		CARGO="$WORK/bin/cargo" RUST_RELEASE_RUST_SRC=/rs RUST_RELEASE_RUSTC_HASH=h \
		CARGO_HOME=/ch "$@" 2>&1
}
# release_check <description> <output> <fixed strings the output holds...>, with !<string> for
# one it must not hold.
release_check() {
	local description=$1 output=$2 expected
	shift 2
	for expected in "$@"; do
		local held=0
		grep -qF -- "${expected#!}" <<<"$output" && held=1
		if { [[ $expected == !* ]] && ((held)); } || { [[ $expected != !* ]] && ((!held)); }; then
			echo "FAIL - rust-release.mk: $description ($expected)"
			while IFS= read -r line; do printf '       %s\n' "$line"; done <<<"$output"
			fail=1
			return
		fi
	done
	echo "ok   - rust-release.mk: $description"
}
cp_from='cp "%s/x86_64-unknown-linux-musl/release/myapp"'
fixed="--remap-path-prefix=$WORK=/src --remap-path-prefix=/ch=/cargo --remap-path-prefix=/rs=/rustc/h"
out=$(release_dry_run /custom/t "") || true
# shellcheck disable=SC2059 # cp_from is the format
release_check "the copy and the remap follow cargo's target directory" "$out" \
	"$(printf "$cp_from" /custom/t)" "$fixed --remap-path-prefix=/custom/t=/src/target\"" \
	"!=/target "
release_check "cargo is asked once per run" "calls=$(wc -l <"$CARGO_CALLS" | tr -d ' ');" "calls=1;"
out=$(release_dry_run "$WORK/target" "$WORK/target") || true
# shellcheck disable=SC2059 # cp_from is the format
release_check "a target directory inside the checkout keeps the /src remap alone" "$out" \
	"$(printf "$cp_from" "$WORK/target")" "$fixed\"" "!=/src/target"
out=$(release_dry_run "$WORK/target/" "$WORK/target/") || true
release_check "the checkout's target/ with a trailing slash keeps the /src remap alone" "$out" \
	"$fixed\"" "!=/src/target"
out=$(release_dry_run "$WORK/build" "$WORK/build") || true
# shellcheck disable=SC2059 # cp_from is the format
release_check "another target directory inside the checkout is remapped to /src/target" "$out" \
	"$(printf "$cp_from" "$WORK/build")" "$fixed --remap-path-prefix=$WORK/build=/src/target\""
out=$(release_dry_run "$WORK/target" /b) || true
# shellcheck disable=SC2059 # cp_from is the format
release_check "a build directory outside the checkout is remapped" "$out" \
	"$(printf "$cp_from" "$WORK/target")" "$fixed --remap-path-prefix=/b=/src/target\"" \
	"!--remap-path-prefix=$WORK/target"
out=$(release_dry_run /ch/build/target /ch/build) || true
release_check "a build directory in the cargo home, and a target directory in it, win" "$out" \
	"$fixed --remap-path-prefix=/ch/build=/src/target --remap-path-prefix=/ch/build/target=/src/target\""
out=$(release_dry_run "${WORK%/*}" "${WORK%/*}") || true
release_check "a checkout inside the target directory stays /src" "$out" \
	"$fixed --remap-path-prefix=${WORK%/*}=/src/target --remap-path-prefix=$WORK=/src\""
out=$(FAKE_METADATA='{"target_directory":"/m","build_directory":"/m"}' release_dry_run /custom/t /b) || true
# shellcheck disable=SC2059 # cp_from is the format
release_check "workspace metadata keys of the same name are not read" "$out" \
	"$(printf "$cp_from" /custom/t)" "--remap-path-prefix=/b=/src/target" "!/m="
out=$(release_dry_run /custom/t "" RUST_RELEASE_TARGET_DIR="/a b") || true
release_check "a target directory set with a space stops" "$out" \
	"a target or build directory with a space cannot be remapped"
out=$(release_dry_run /h/ "" CARGO_HOME=/h/c) || true
release_check "a trailing slash on a directory holding the cargo home keeps the /cargo remap last" \
	"$out" "--remap-path-prefix=/h=/src/target --remap-path-prefix=/h/c=/cargo\""
out=$(release_dry_run "/a b" "") || true
release_check "a target directory with a space stops" "$out" \
	"cannot read cargo's target directory; set RUST_RELEASE_TARGET_DIR"
# make 4.4 and later give $(shell) the command line's variables by themselves, so this passes
# there without the variables passed by name; make 4.3 (ubuntu-latest, Debian 12) needs them.
out=$(release_dry_run /custom/t /custom/t CARGO_TARGET_DIR=/cli/t) || true
# shellcheck disable=SC2059 # cp_from is the format
release_check "a CARGO_TARGET_DIR on make's command line reaches cargo" "$out" \
	"$(printf "$cp_from" /cli/t)" "--remap-path-prefix=/cli/t=/src/target"
if out=$(make --no-print-directory -n -C "$WORK" rust-release-binaries BIN_NAME=myapp \
	RUST_RELEASE_PLATFORMS=linux/amd64 CARGO=false 2>&1) ||
	! grep -q "cannot read cargo's target directory; set RUST_RELEASE_TARGET_DIR" <<<"$out"; then
	echo "FAIL - rust-release.mk: a cargo that cannot report its target directory does not stop"
	while IFS= read -r line; do printf '       %s\n' "$line"; done <<<"$out"
	fail=1
else
	echo "ok   - rust-release.mk: a cargo that cannot report its target directory stops"
fi

# rust.mk's rust-dist copies from cargo's target directory (a build.target-dir that only cargo
# knows), asks cargo once for two expansions, and stops when cargo cannot report it rather than
# copying from target/.
cat >"$WORK/Makefile" <<MAKEFILE
REPO_ROOT := $WORK
include $ROOT/.mk/help.mk
include $ROOT/.mk/rust.mk
again: rust-dist
	cp "\$(RUST_TARGET_DIR)/again" /dev/null
MAKEFILE
: >"$CARGO_CALLS"
out=$(FAKE_TARGET_DIR=/custom/t make --no-print-directory -n -C "$WORK" again BIN_NAME=myapp \
	CARGO="$WORK/bin/cargo" 2>&1) || true
if [[ $out != *'cp "/custom/t/release/myapp" "dist/myapp"'* ]]; then
	echo "FAIL - rust.mk: rust-dist does not copy from cargo's target directory"
	while IFS= read -r line; do printf '       %s\n' "$line"; done <<<"$out"
	fail=1
elif [[ $(wc -l <"$CARGO_CALLS" | tr -d ' ') != 1 ]]; then
	echo "FAIL - rust.mk: rust-dist asks cargo more than once"
	fail=1
else
	echo "ok   - rust.mk: rust-dist copies from cargo's target directory, asking cargo once"
fi
out=$(FAKE_TARGET_DIR=/custom/t make --no-print-directory -n -C "$WORK" rust-dist BIN_NAME=myapp \
	CARGO="$WORK/bin/cargo" RUST_TARGET_DIR=/set 2>&1) || true
if [[ $out != *'cp "/set/release/myapp" "dist/myapp"'* ]]; then
	echo "FAIL - rust.mk: a RUST_TARGET_DIR the consumer sets is not used"
	while IFS= read -r line; do printf '       %s\n' "$line"; done <<<"$out"
	fail=1
else
	echo "ok   - rust.mk: a RUST_TARGET_DIR the consumer sets is used"
fi
if out=$(make --no-print-directory -n -C "$WORK" rust-dist BIN_NAME=myapp CARGO=false 2>&1) ||
	! grep -q "cannot read cargo's target directory (run cargo metadata to see why); set RUST_TARGET_DIR" <<<"$out"; then
	echo "FAIL - rust.mk: a cargo that cannot report its target directory does not stop rust-dist"
	while IFS= read -r line; do printf '       %s\n' "$line"; done <<<"$out"
	fail=1
else
	echo "ok   - rust.mk: a cargo that cannot report its target directory stops rust-dist"
fi

# A file's modification time in seconds: GNU stat, else BSD/macOS stat.
mtime() {
	stat -c %Y "$1" 2>/dev/null || stat -f %m "$1"
}

sync_case() {
	local label=$1 web_dir=$2 consumer=$WORK/sync-$1
	mkdir -p "$consumer/web/node_modules" "$consumer/src"
	touch "$consumer/web/package.json" "$consumer/web/package-lock.json"
	touch "$consumer/web/node_modules/.package-lock.json"
	printf 'one\n' >"$consumer/src/index.html"
	printf 'two\n' >"$consumer/src/app.js"
	printf 'gone\n' >"$consumer/src/old.js"
	cat >"$consumer/Makefile" <<MAKEFILE
REPO_ROOT := $consumer
include $ROOT/.mk/help.mk
include $ROOT/.mk/web.mk
MAKEFILE
	local build=(make --no-print-directory -s -C "$consumer" web-build WEB_DIR="$web_dir"
		WEB_DIST_SYNC_DIR="$web_dir/dist")
	local dist=$consumer/web/dist problem="" before=""
	PATH="$WORK/bin:$PATH" APP_SRC="$consumer/src" "${build[@]}" >/dev/null 2>&1 ||
		problem="the first build failed"
	if [[ -z $problem ]]; then
		# touch -t is POSIX; the time it sets is read back rather than assumed.
		touch -t 200101010000 "$dist/index.html" "$dist/app.js"
		before=$(mtime "$dist/index.html")
		printf 'three\n' >"$consumer/src/app.js"
		rm "$consumer/src/old.js"
		PATH="$WORK/bin:$PATH" APP_SRC="$consumer/src" "${build[@]}" >/dev/null 2>&1 ||
			problem="the second build failed"
	fi
	if [[ -z $problem ]]; then
		if [[ $(mtime "$dist/index.html") != "$before" ]]; then
			problem="an unchanged file got a new modification time"
		elif [[ $(cat "$dist/app.js") != three ]]; then
			problem="a changed file was not updated"
		elif [[ -e $dist/old.js ]]; then
			problem="a file the build no longer makes was not deleted"
		elif [[ -e $consumer/web/web ]]; then
			problem="the build wrote under WEB_DIR/WEB_DIR"
		fi
	fi
	if [[ -n $problem ]]; then
		echo "FAIL - web.mk: WEB_DIST_SYNC_DIR with $label WEB_DIR: $problem"
		fail=1
	else
		echo "ok   - web.mk: WEB_DIST_SYNC_DIR with $label WEB_DIR syncs only changed files"
	fi
}
sync_case relative web
sync_case absolute "$WORK/sync-absolute/web"

exit "$fail"
