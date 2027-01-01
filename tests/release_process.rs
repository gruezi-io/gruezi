//! Exercise candidate preparation and the explicit signed commit in disposable repositories.

#[path = "release_support/mod.rs"]
mod release_support;

use anyhow::Result;
use release_support::{ReleaseFixture, text, write_executable};
use std::fs;

fn sandbox() -> Result<ReleaseFixture> {
    let fixture = ReleaseFixture::new()?;
    fixture.git(&fixture.work, &["switch", "--quiet", "-c", "sandbox"])?;
    fixture.git(&fixture.other, &["tag", "1.2.3"])?;
    fixture.git(&fixture.other, &["push", "--quiet", "origin", "1.2.3"])?;
    // The real test recipe builds native packages. The fake only needs to
    // record when the recipe runs and inject changes in the temporary worktree.
    for (tool, version) in [("cargo-deb", "3.8.0"), ("cargo-generate-rpm", "0.21.1")] {
        write_executable(
            &fixture.bin.join(tool),
            &format!("#!/bin/sh\nprintf '%s\\n' '{tool} {version}'\n"),
        )?;
    }
    write_executable(&fixture.bin.join("pgrep"), "#!/bin/sh\nexit 1\n")?;
    fs::create_dir_all(fixture.work.join("scripts"))?;
    fs::write(
        fixture.work.join("scripts/test-release-develop.sh"),
        "exit 0\n",
    )?;
    fixture.git(&fixture.work, &["add", "scripts"])?;
    fixture.git(
        &fixture.work,
        &["commit", "--quiet", "-m", "Stub nested recovery tests"],
    )?;
    Ok(fixture)
}

fn refs(fixture: &ReleaseFixture) -> Result<String> {
    fixture.git(
        &fixture.origin,
        &["for-each-ref", "--format=%(refname) %(objectname)"],
    )
}

#[tokio::test]
async fn bump_leaves_tested_files_ready_for_a_separate_commit() -> Result<()> {
    for (recipe, version) in [
        ("bump", "1.2.4"),
        ("bump-minor", "1.3.0"),
        ("bump-major", "2.0.0"),
    ] {
        let fixture = sandbox()?;
        let remote = refs(&fixture)?;
        let head = fixture.git(&fixture.work, &["rev-parse", "HEAD"])?;
        let output = fixture.run("just", &[recipe], &[]).await?;
        assert!(output.status.success(), "{}", text(&output));
        assert!(text(&output).contains(&format!("Prepared {version}")));
        assert_eq!(refs(&fixture)?, remote);
        assert_eq!(fixture.git(&fixture.work, &["rev-parse", "HEAD"])?, head);
        assert_eq!(
            fixture.git(&fixture.work, &["diff", "--name-only"])?,
            "CHANGELOG.md\nCargo.lock\nCargo.toml"
        );
        assert_eq!(
            fixture.git(&fixture.work, &["diff", "--cached", "--name-only"])?,
            ""
        );
        for path in ["Cargo.toml", "Cargo.lock"] {
            assert!(
                fs::read_to_string(fixture.work.join(path))?
                    .contains(&format!("version = \"{version}\""))
            );
        }
        let changelog = fs::read_to_string(fixture.work.join("CHANGELOG.md"))?;
        assert!(changelog.contains(&format!("## [{version}] - ")));
        assert!(changelog.contains("- Fixture changes."));
        assert!(!changelog.contains("## Unreleased"));
        fixture.git(
            &fixture.work,
            &[
                "commit",
                "--quiet",
                "-S",
                "-m",
                &format!("Bump version to {version}"),
                "--",
                "Cargo.toml",
                "Cargo.lock",
                "CHANGELOG.md",
            ],
        )?;
        assert_eq!(
            fixture.git(&fixture.work, &["log", "-1", "--format=%G? %s"])?,
            format!("G Bump version to {version}")
        );
        assert_eq!(refs(&fixture)?, remote);
        assert_eq!(fixture.git(&fixture.work, &["status", "--porcelain"])?, "");
        assert_eq!(
            fixture
                .git(&fixture.work, &["worktree", "list", "--porcelain"])?
                .matches("worktree ")
                .count(),
            1
        );
        let calls = fixture.calls("cargo")?;
        let checks = calls.iter().filter(|call| *call == "test --locked").count();
        assert_eq!(checks, 2);
    }
    Ok(())
}

#[tokio::test]
async fn failed_candidate_preserves_checkout_and_remote_refs() -> Result<()> {
    for failure in [
        "fail-test",
        "fail-set-version",
        "fail-update",
        "fail-candidate-test",
        "verify-modify-unrelated",
        "verify-stage-unrelated",
        "wrong-bump",
    ] {
        let fixture = sandbox()?;
        let remote = refs(&fixture)?;
        let head = fixture.git(&fixture.work, &["rev-parse", "HEAD"])?;
        fs::write(fixture.bin.join(failure), "")?;
        let output = fixture.run("just", &["bump"], &[]).await?;
        assert!(!output.status.success(), "{failure}: {}", text(&output));
        assert_eq!(refs(&fixture)?, remote);
        assert_eq!(fixture.git(&fixture.work, &["rev-parse", "HEAD"])?, head);
        assert_eq!(fixture.git(&fixture.work, &["status", "--porcelain"])?, "");
        assert_eq!(
            fixture
                .git(&fixture.work, &["worktree", "list", "--porcelain"])?
                .matches("worktree ")
                .count(),
            1
        );
    }
    Ok(())
}

#[tokio::test]
async fn bump_refuses_reserved_branches_and_dirty_files() -> Result<()> {
    let fixture = sandbox()?;
    let remote = refs(&fixture)?;
    fixture.git(&fixture.work, &["branch", "main", "origin/main"])?;
    for branch in ["develop", "main"] {
        fixture.git(&fixture.work, &["switch", "--quiet", branch])?;
        let output = fixture.run("just", &["bump"], &[]).await?;
        assert!(!output.status.success(), "{}", text(&output));
        assert!(text(&output).contains("Bump from sandbox"));
    }
    fixture.git(&fixture.work, &["switch", "--quiet", "sandbox"])?;
    fs::write(fixture.work.join("notes.txt"), "keep me\n")?;
    let output = fixture.run("just", &["bump"], &[]).await?;
    assert!(!output.status.success());
    assert_eq!(
        fs::read_to_string(fixture.work.join("notes.txt"))?,
        "keep me\n"
    );
    assert_eq!(fixture.calls("cargo")?, [] as [String; 0]);
    assert_eq!(refs(&fixture)?, remote);
    Ok(())
}

#[tokio::test]
async fn bump_must_follow_the_latest_stable_tag() -> Result<()> {
    let fixture = sandbox()?;
    fixture.git(&fixture.other, &["tag", "1.2.4"])?;
    fixture.git(&fixture.other, &["push", "--quiet", "origin", "1.2.4"])?;
    let head = fixture.git(&fixture.work, &["rev-parse", "HEAD"])?;
    let output = fixture.run("just", &["bump"], &[]).await?;
    assert!(!output.status.success());
    assert!(text(&output).contains("After 1.2.4"));
    assert_eq!(fixture.git(&fixture.work, &["rev-parse", "HEAD"])?, head);
    assert_eq!(fixture.git(&fixture.work, &["status", "--porcelain"])?, "");
    Ok(())
}
