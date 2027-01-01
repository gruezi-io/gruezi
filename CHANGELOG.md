# Changelog

## [0.1.11] - 2027-01-01

### Added

- Add optional HA application lifecycle commands and report their results in the status API and CLI.
- Ship the Experimental MariaDB 11.8 HA adapter in the Linux packages, with an operator guide and example configurations.

### Changed

- Verify configured application activation before confirming VIP ownership, and verify application release before completing a planned handoff.
- Prepare version bumps on sandbox and promote the signed commit through develop to main.
- Verify draft assets and publish Linux container images for amd64 and arm64.
- Update Rust and GitHub Actions dependencies.
