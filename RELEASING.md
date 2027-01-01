# Releasing

Prepare the version on `sandbox`, promote the same commit to `develop`, and
choose when to publish with `just release`. GitHub creates the version tag when
the verified draft is published.

## Prepare and publish

Install the [test prerequisites](CONTRIBUTING.md#development-setup),
Git, Cargo Edit (`cargo set-version`), and the GitHub CLI.
Authenticate `gh` for the release repository and configure a Git signing key
that GitHub recognizes. The `origin` fetch and push URLs must identify that same
GitHub.com repository.

1. Commit your changes on `sandbox`, including release notes under
   `## Unreleased` in `CHANGELOG.md`. Run the bump from the clean branch.

   ```sh
   git switch sandbox
   # Substitute bump-minor or bump-major for a minor or major release.
   just bump
   ```

   The bump runs `just test`, then prepares the new version in a temporary
   Git worktree. It checks the version against the latest stable tag, runs
   `cargo update`, and changes `## Unreleased` to `## [X.Y.Z] - YYYY-MM-DD`
   using the UTC date. When there are no pending notes, it adds a dependency
   update entry. After a second `just test` passes, the recipe applies the tested
   version changes to the `sandbox` checkout for review. A failed candidate
   leaves your checkout intact.

2. Review the version changes, create a signed commit, and push it to `sandbox`.

   ```sh
   git diff
   version=$(just version) &&
     git commit -S -m "Bump version to $version" -- Cargo.toml Cargo.lock CHANGELOG.md &&
     candidate=$(git rev-parse HEAD) &&
     git push origin "${candidate}:refs/heads/sandbox"
   ```

3. Wait for Test & Build's **CI OK** on that `sandbox` SHA. CI builds and
   smoke-tests the runtime image on both Linux architectures. Fast-forward
   `develop` to the tested commit and push it.

   ```sh
   git switch develop &&
     git pull --ff-only origin develop &&
     git merge --ff-only "$candidate" &&
     git push origin "${candidate}:refs/heads/develop"
   ```

   Use the same full SHA if you resume in another shell. The fast-forward merge
   preserves the commit tested on `sandbox`.

4. Wait for **CI OK** on the `develop` push. When you are ready to publish, run
   `just release`. It captures the remote `develop` SHA, checks the gate, and
   checks for a Release run for that SHA. It reuses a successful run,
   follows an active run, or retries the original run once. It dispatches
   a new run when there is no applicable run, draft, or version tag.
   Optional coverage can finish independently. After Release succeeds,
   the recipe checks the gate again and fast-forwards `main` to that SHA.

   GitHub already has `release.yml` registered on `main`. The dispatch runs
   the workflow at the selected `develop` ref.
   [GitHub workflow dispatch](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/manually-run-a-workflow)

![Release overview from a signed sandbox candidate to the tested SHA on main](.github/diagrams/releasing/overview.svg)

[D2 source](.github/diagrams/releasing/overview.d2)

<details>
<summary>Mermaid version</summary>

```mermaid
flowchart TD
    S["Prepare the candidate on sandbox<br/>Test, bump, date the changelog, and test again<br/>Sign the commit, push it, and wait for CI OK"]
    D["Qualify the same SHA on develop<br/>Fast-forward develop and wait for CI OK"]
    R["Publish with just release<br/>Build and verify the draft<br/>Publish the release, creating the tag at that SHA<br/>Publish or verify the crate and image"]
    M["Promote the released SHA to main<br/>Recheck develop CI and fast-forward main"]
    S --> D --> R --> M
```

</details>

### What `just release` does

The [Release workflow](.github/workflows/release.yml) builds the archives, Linux
packages, and crate using one resolved Rust version. The release contains x86-64
and AArch64 Linux musl archives, DEB and RPM packages for both architectures,
the source crate, and `SHA256SUMS`. It checks the file set,
writes `SHA256SUMS`, and attests the build. It takes the release notes from
the matching version in `CHANGELOG.md` and stops if the notes are missing.
Before publishing the draft it
checks the uploaded asset digests, the latest stable tag, and the crates.io
checksum if the version already exists there. It verifies the public tag and
downloaded files, then publishes or verifies the crate on crates.io and the
multi-architecture image on GHCR. The image uses the static binaries from the
release archives and includes `ip` and `arping` for Linux VIP operations. IPv6
VIP announcements require a configured `ndsend` command. The workflow verifies both variants and attests the image
index before assigning the version tag. An existing version tag is verified
against the release binaries on retry.

![Release sequence showing the SHA-pinned dispatch, artifact publication, and final push to main](.github/diagrams/releasing/sequence.svg)

[D2 source](.github/diagrams/releasing/sequence.d2)

<details>
<summary>Mermaid version</summary>

```mermaid
sequenceDiagram
    actor O as Operator
    participant R as just release
    participant C as develop CI
    participant W as Release workflow
    participant M as main

    O->>R: Run when ready to publish
    R->>R: Capture remote develop SHA
    R->>C: Require CI OK for that SHA
    C-->>R: CI OK passed
    R->>W: Dispatch with expected SHA, or find its run
    W-->>R: Return run ID
    R->>W: Follow the returned run ID
    W->>W: Guard, build, and verify draft
    W->>W: Publish release and tag
    W->>W: Verify assets and publish or verify crate and image
    W-->>R: Release succeeded
    R->>C: Require CI OK again
    C-->>R: CI OK passed
    R->>M: Fast-forward to released SHA
```

</details>

After the first stable tag, each new release must be the next patch, minor, or
major version above the highest stable tag. For example, after `0.22.4` the
allowed versions are `0.22.5`, `0.23.0`, and `1.0.0`. Releasing `0.22.6`
requires `0.22.5` to be tagged first. Both the bump recipe and the workflow
enforce this sequence.

## When something fails

![Recovery paths for a CI refusal, a release job failure, or an interrupted push to main](.github/diagrams/releasing/recovery.svg)

[D2 source](.github/diagrams/releasing/recovery.d2)

<details>
<summary>Mermaid version</summary>

```mermaid
flowchart TD
    F{"Where did it stop?"}
    F -->|CI or guard| C["Inspect CI or the guard<br/>for the candidate SHA"]
    F -->|Release job| N{"Need a new commit?"}
    F -->|Release succeeded| V["Run just release again<br/>It checks the Release run and develop CI"]
    N -->|No| R["Fix the cause, then run just release again<br/>It retries failed jobs on the original run"]
    N -->|Yes| T{"Version tagged?"}
    T -->|Untagged| K["Fix on sandbox<br/>Keep the version if still eligible"]
    T -->|Tagged| B["Fix on sandbox<br/>Bump as the last commit"]
    K --> Q["Push the candidate and wait for sandbox CI OK<br/>Fast-forward develop to that SHA and push<br/>Wait for develop CI OK and run just release"]
    B --> Q
    V --> M["Fast-forward main<br/>to the released SHA"]
```

</details>

- **CI or guard refused the release.** Check the workflow link and the SHA.
  Rerun failed CI jobs on the same push run for a transient failure. A source
  fix goes through `sandbox` and a fresh CI run.
- **The failure can be fixed on the same commit.** After a transient failure
  or a publishing settings fix, run `just release` again. It tries the
  original run once and waits for the new attempt. Before tagging, a
  cancelled or timed-out run restarts with all jobs under the same run ID.
  A tagged run retries only failed jobs. The same run can replace its own
  incomplete draft before tagging or finish
  verifying and publishing after tagging. For a published version, the
  recipe uses the publishing run recorded in the release notes. If it
  cannot match that run to the same commit, check the original run in GitHub.
  GitHub limits retries to 30 days. If the original run can no longer be
  retried, inspect any incomplete draft before qualifying a fresh candidate.
- **The CLI exited or the push to `main` failed.** Run `just release` again.
  It works on the current remote `develop`. When a Release run for that commit
  already succeeded, it only checks `develop`'s **CI OK** and fast-forwards
  `main`. When one is under way, it follows it. Since listing and dispatch
  are separate requests, two overlapping calls can dispatch two runs before
  GitHub lists the first. The workflow runs them in sequence, and the release
  guard refuses a version an earlier run already tagged. To finish by hand,
  verify that the run succeeded, that its SHA matches the published tag, and
  that `develop`'s **CI OK** passed for that SHA. Then run
  `git push origin <released-sha>:refs/heads/main`.
- **CI fails after `main` advances.** The GitHub release, crates.io package,
  and GHCR image remain available at the released version. Rerun failed jobs
  for a transient failure. Ship any source fix in the next version.

### Fix the source and release again

1. Switch to `sandbox`, make the fix, run `just test`, and make a signed commit.
2. Keep the existing bump if that version is still untagged and eligible. If
   the version has a release tag, run the next bump and sign the version
   commit after the source fix. A newer tag or unresolved crates.io checksum
   conflict can also require a different allowed version. Keep published tags
   in place.
3. Push `sandbox` and wait for **CI OK**. Fast-forward `develop` to that exact
   SHA and push it. Wait for `develop`'s own **CI OK**, then run `just release`
   when ready to publish.

If an earlier run left an incomplete draft for the same version, it belongs to
that run. Before starting a new run, confirm the earlier run has stopped and
remove its draft once you have verified that it is unpublished.

## Verify a download

Download the asset and `SHA256SUMS` from the release. Substitute the downloaded asset's path in the commands below.

```sh
repo=gruezi-io/gruezi
asset=path/to/downloaded-asset
sha256sum --check --ignore-missing SHA256SUMS
gh attestation verify "$asset" --repo "$repo" \
  --signer-workflow "$repo/.github/workflows/release.yml"
```

The release notes record the source SHA and the resolved Rust version.

To verify a container image, use the pinned OCI reference from the Release
run's summary.

```sh
repo=gruezi-io/gruezi
image=ghcr.io/gruezi-io/gruezi
gh attestation verify "oci://$image@sha256:<index-digest>" --repo "$repo" \
  --signer-workflow "$repo/.github/workflows/release.yml"
```

## Settings

- **Branches.** Make `main` the default branch. Require `CI OK` from GitHub
  Actions on `main`. Require signed commits and linear history on `main` and
  `develop`, and disallow force pushes and deletions. Permit the operator to
  fast-forward both branches directly. `develop` receives the candidate and
  then runs CI.
- **Tags and releases.** Protect stable version tags from updates and
  deletion and permit the release workflow to create them. Enable GitHub
  immutable releases where available.
- **Actions.** Use read-only defaults and grant write permissions to the jobs
  that need them. Environments used by the release must allow `develop`.
  Check your GitHub plan's support for branch protection and attestations
  when adopting the template in a private repository.
- **crates.io.** Configure Trusted Publishing for this repository and
  `release.yml` on the existing crate. Keep that workflow filename stable.
  For a new crate, follow the registry's [first-publish instructions](https://crates.io/docs/trusted-publishing)
  before configuring the trusted publisher.
- **GHCR.** The image job publishes with the repository's `GITHUB_TOKEN`.
  Review the package's visibility after its first release. New packages are
  private by default. Set visibility for your consumers or grant the cluster
  pull access. See [Container registry permissions](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry).
