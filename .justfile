set shell := ["zsh", "-uc"]

import ".justfiles/release.just"

export RELEASE_BUMP_BRANCH := "sandbox"
export RELEASE_BUMP_FILES := `git ls-tree --name-only HEAD -- CHANGELOG.md 2>/dev/null || true`

# Get the current user's UID and GID
uid := `id -u`
gid := `id -g`
root := justfile_directory()
net := "gruezi-net"
subnet := "172.31.21.0/24"
image := "localhost/gruezi:test"
node_a := "gruezi-ha-a"
node_b := "gruezi-ha-b"
api_a := "19376"
api_b := "29376"

default: test
  @just --list

setup-network:
  podman network inspect {{net}} >/dev/null 2>&1 || podman network create --subnet {{subnet}} {{net}}

build-image:
  cargo build
  podman build -t {{image}} -f {{root}}/Containerfile {{root}}

stop-ha:
  @for c in {{node_a}} {{node_b}}; do \
        podman stop $$c 2>/dev/null || true; \
        podman rm $$c 2>/dev/null || true; \
  done

test-ha: setup-network build-image stop-ha
  podman run --replace -d --name {{node_a}} \
    --cap-add NET_ADMIN \
    --network {{net}} --ip 172.31.21.11 \
    -p {{api_a}}:9376 \
    -v {{root}}/examples/ha-node-a.yaml:/etc/gruezi/gruezi.yaml:ro \
    {{image}} start --config /etc/gruezi/gruezi.yaml
  podman run --replace -d --name {{node_b}} \
    --cap-add NET_ADMIN \
    --network {{net}} --ip 172.31.21.12 \
    -p {{api_b}}:9376 \
    -v {{root}}/examples/ha-node-b.yaml:/etc/gruezi/gruezi.yaml:ro \
    {{image}} start --config /etc/gruezi/gruezi.yaml
  @echo "HA containers created."
  @echo "Query node A: cargo run -- status --node 127.0.0.1:{{api_a}}"
  @echo "Query node B: cargo run -- status --node 127.0.0.1:{{api_b}}"
  podman ps -a --filter name={{node_a}} --filter name={{node_b}}

logs-ha:
  podman logs {{node_a}}
  podman logs {{node_b}}

status-ha:
  cargo run -- status --node 127.0.0.1:{{api_a}}
  cargo run -- status --node 127.0.0.1:{{api_b}}

# Test suite
test: clippy fmt test-prerequisites
  cargo test --locked
  bash scripts/test-release-develop.sh

# Real-package tests require these exact tools and a native release binary.
# Install the pinned tools through mise or the commands in CONTRIBUTING.md.
test-prerequisites:
  test "$(cargo-deb --version)" = "cargo-deb 3.8.0"
  test "$(cargo-generate-rpm --version)" = "cargo-generate-rpm 0.21.1"
  cargo build --release --locked

# Linting
clippy:
  cargo clippy --locked --all-targets --all-features

# Formatting check
fmt:
  cargo fmt --all -- --check

# Coverage report
coverage: test-prerequisites
  CARGO_INCREMENTAL=0 RUSTFLAGS='-Cinstrument-coverage' LLVM_PROFILE_FILE='coverage-%p-%m.profraw' cargo test
  grcov . --binary-path ./target/debug/deps/ -s . -t html --branch --ignore-not-existing --ignore '../*' --ignore "/*" -o target/coverage/html
  firefox target/coverage/html/index.html
  rm -rf *.profraw

# Build a Debian package from the release binary and contrib assets
package-deb:
  cargo build --release --locked
  cargo deb --no-build

# Build an RPM package from the release binary and contrib assets
package-rpm:
  cargo build --release --locked
  cargo generate-rpm

# Update dependencies
update:
  cargo update

# Clean build artifacts
clean:
  cargo clean

# Get current version
version:
    @cargo metadata --no-deps --format-version 1 | jq -r '.packages[0].version'

[private]
_release-bump-metadata version:
    @bash .github/scripts/changelog.sh release {{quote(version)}}

# Release the tested develop commit and fast-forward main
release:
    @bash .github/scripts/release-develop.sh

# On-demand Jaeger for the devcontainer (compose "observability" profile)
obs-dev:
  {{root}}/scripts/obs-dev up

# Stop the on-demand devcontainer Jaeger
obs-dev-stop:
  {{root}}/scripts/obs-dev down

jaeger:
  podman run --rm -d --name jaeger \
    -e COLLECTOR_OTLP_ENABLED=true \
    -p 16686:16686 \
    -p 4317:4317 \
    -p 4318:4318 \
    jaegertracing/all-in-one:latest

stop-containers:
  @for c in jaeger; do \
        podman stop $c 2>/dev/null || true; \
  done
