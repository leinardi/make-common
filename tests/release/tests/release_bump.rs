/*
 * MIT License
 *
 * Copyright (c) 2026 Roberto Leinardi
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in all
 * copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 * SOFTWARE.
 */

//! `scripts/app-release-bump.sh` in scratch repositories: Lumen's meson.build and metainfo, with its
//! legacy releases, and a two-member Cargo workspace with no dependencies.
//!
//! The successful bumps check the four files, the `<release>` entry (the text of the first release and
//! of the first stable one, the `feat` and `fix` subjects since the last tag and the `Release-Note:`
//! trailers after them, the removal of an entry that was never published) and that nothing else
//! changed. Every refusal is the negative control of a bump: it fails and leaves the tree exactly as
//! it was.

use std::sync::LazyLock;

use regex::Regex;
use release_scripts_tests::app::{ANVIL, App, CONF, LUMEN};
use release_scripts_tests::scratch::{Run, Scratch};

const SCRIPT: &str = "scripts/app-release-bump.sh";
const FIRST: &str = "build-aux/release-notes/first.txt";
const FIRST_STABLE: &str = "build-aux/release-notes/first-stable.txt";
const METAINFO: &str = "data/org.example.Lumen.metainfo.xml.in.in";

/// 2023-11-14 in UTC: the date every bump here writes.
const EPOCH: &str = "1700000000";
const DATE: &str = "2023-11-14";

/// The releases of the application Lumen replaces, newest first: its tags and its `<release>` entries.
const LEGACY: [&str; 5] = ["0.7.6", "0.7.5", "0.7.0", "0.6.0", "0.5.0"];

const ROOT_MANIFEST: &str = r#"[workspace]
members = [".", "engine"]
resolver = "3"

[package]
name = "lumen"
# The release workflow sets the version.
version = "0.0.0"
edition = "2024"
publish = false

[dependencies]
engine = { path = "engine" }
"#;

const MEMBER_MANIFEST: &str = r#"[package]
name = "engine"
version = "0.0.0"
edition = "2024"
publish = false
"#;

fn regex(pattern: &str) -> Regex {
    Regex::new(pattern).unwrap_or_else(|error| panic!("invalid pattern {pattern}: {error}"))
}

static RELEASE_LINE: LazyLock<Regex> =
    LazyLock::new(|| regex(r#"^    <release version="([^"]+)" date="([^"]+)""#));
static ITEM: LazyLock<Regex> = LazyLock::new(|| regex(r"^          <li>(.*)</li>$"));

/// The `(version, date)` of every `<release>`, newest first.
fn releases(metainfo: &str) -> Vec<(String, String)> {
    metainfo
        .lines()
        .filter_map(|line| RELEASE_LINE.captures(line))
        .map(|captures| (captures[1].to_owned(), captures[2].to_owned()))
        .collect()
}

fn versions(metainfo: &str) -> Vec<String> {
    releases(metainfo)
        .into_iter()
        .map(|(version, _)| version)
        .collect()
}

/// The `<li>` texts of the `<release>` of `version`.
fn items(metainfo: &str, version: &str) -> Vec<String> {
    let start = format!("    <release version=\"{version}\"");
    metainfo
        .lines()
        .skip_while(|line| !line.starts_with(&start))
        .take_while(|line| *line != "    </release>")
        .filter_map(|line| ITEM.captures(line).map(|captures| captures[1].to_owned()))
        .collect()
}

/// The version of the `name` entry of Cargo.lock.
fn locked(scratch: &Scratch, name: &str) -> String {
    let lock = scratch.read("Cargo.lock");
    let entry = format!("name = \"{name}\"\nversion = \"");
    let start = lock
        .find(&entry)
        .unwrap_or_else(|| panic!("Cargo.lock has no {name} entry:\n{lock}"))
        + entry.len();
    lock[start..]
        .split('"')
        .next()
        .unwrap_or_default()
        .to_owned()
}

/// A workspace at `0.0.0`, committed, with the legacy tags `0.5.0` … `0.7.6` unless `legacy` is
/// false.
fn workspace(legacy: bool) -> Scratch {
    let scratch = uncommitted(LUMEN);
    scratch.commit("chore(repo): initial commit");
    if legacy {
        for version in LEGACY.iter().rev() {
            scratch.commit(&format!("chore(release): {version}"));
            scratch.tag(version);
        }
    }
    scratch
}

/// A checkout of `app` with a root package of its name and a member beside it.
fn uncommitted(app: App) -> Scratch {
    let scratch = app.checkout();
    scratch.write("Cargo.toml", &ROOT_MANIFEST.replace("lumen", app.module));
    scratch.write("src/lib.rs", "");
    scratch.write("engine/Cargo.toml", MEMBER_MANIFEST);
    scratch.write("engine/src/lib.rs", "");
    let generated = cargo(&scratch, &["generate-lockfile", "--offline"]);
    assert!(
        generated.success,
        "cargo generate-lockfile: {}",
        generated.text
    );
    scratch
}

/// Runs cargo in the scratch repository, with the toolchain running these tests.
fn cargo(scratch: &Scratch, args: &[&str]) -> Run {
    let output = std::process::Command::new(cargo_binary())
        .args(args)
        .current_dir(scratch.path())
        .output()
        .unwrap_or_else(|error| panic!("run cargo {args:?}: {error}"));
    Run {
        success: output.status.success(),
        text: String::from_utf8_lossy(&output.stderr).into_owned(),
    }
}

fn cargo_binary() -> String {
    std::env::var("CARGO").unwrap_or_else(|_| "cargo".to_owned())
}

fn bump(scratch: &Scratch, version: &str) -> Run {
    let cargo = cargo_binary();
    scratch.run(
        SCRIPT,
        &[version],
        &[("CARGO", &cargo), ("SOURCE_DATE_EPOCH", EPOCH)],
    )
}

fn bump_ok(scratch: &Scratch, version: &str) {
    let run = bump(scratch, version);
    assert!(run.success, "bump to {version} failed:\n{}", run.text);
    let changed = scratch.git_stdout(&["diff", "--name-only"]);
    assert_eq!(
        changed,
        format!("Cargo.lock\nCargo.toml\n{METAINFO}\nmeson.build"),
        "bump to {version} changed other files"
    );
    assert!(
        scratch
            .read("Cargo.toml")
            .contains(&format!("\nversion = \"{version}\"\n")),
        "Cargo.toml is not at {version}"
    );
    assert!(
        scratch
            .read("meson.build")
            .contains(&format!("\n    version: '{version}',\n")),
        "meson.build is not at {version}"
    );
    assert_eq!(locked(scratch, "lumen"), version, "Cargo.lock lumen");
    assert_eq!(
        locked(scratch, "engine"),
        "0.0.0",
        "Cargo.lock engine must keep its version"
    );
    let metainfo = scratch.read(METAINFO);
    assert_eq!(
        releases(&metainfo).first(),
        Some(&(version.to_owned(), DATE.to_owned())),
        "the newest <release> after the bump to {version}"
    );
}

fn with_legacy(newest: &[&str]) -> Vec<String> {
    newest
        .iter()
        .chain(LEGACY.iter())
        .map(|version| (*version).to_owned())
        .collect()
}

/// The items of a notes file, as the script reads them.
fn notes(file: &str) -> Vec<String> {
    LUMEN
        .read(file)
        .lines()
        .map(|line| line.trim().to_owned())
        .filter(|line| !line.is_empty())
        .collect()
}

#[test]
fn the_first_release_gets_its_own_text() {
    let scratch = workspace(true);
    scratch.commit("feat(view): never listed, there is no v tag yet\n\nRelease-Note: Never listed");
    bump_ok(&scratch, "0.99.0");
    let metainfo = scratch.read(&LUMEN.metainfo());
    assert_eq!(versions(&metainfo), with_legacy(&["0.99.0"]));
    let first = items(&metainfo, "0.99.0");
    assert_eq!(first, notes(FIRST));
    assert_eq!(first.len(), 2, "{first:#?}");
    assert!(
        metainfo.contains(&format!(
            "    <release version=\"0.99.0\" date=\"{DATE}\">\n      <description translate=\"no\">\n"
        )),
        "the entry is not translated:\n{metainfo}"
    );
    // The legacy history is untouched.
    for version in LEGACY {
        assert_eq!(
            items(&metainfo, version),
            items(&LUMEN.read(&LUMEN.metainfo()), version),
            "the legacy entry {version}"
        );
    }

    // Without the file it says so in two words, and an empty file is a mistake.
    let scratch = workspace(true);
    std::fs::remove_file(scratch.join(FIRST)).unwrap_or_else(|error| panic!("{FIRST}: {error}"));
    scratch.commit("docs(release): no text");
    bump_ok(&scratch, "0.99.0");
    assert_eq!(
        items(&scratch.read(&LUMEN.metainfo()), "0.99.0"),
        ["Initial release"]
    );
    let scratch = workspace(true);
    scratch.write(FIRST, "\n  \n");
    scratch.commit("docs(release): an empty text");
    refused(&scratch, "0.99.0", &[], "first.txt holds no text");
}

#[test]
fn the_first_stable_release_gets_its_own_text_or_the_usual_notes() {
    for own_text in [true, false] {
        let scratch = workspace(true);
        if !own_text {
            std::fs::remove_file(scratch.join(FIRST_STABLE))
                .unwrap_or_else(|error| panic!("{FIRST_STABLE}: {error}"));
            scratch.commit("docs(release): no text");
        }
        bump_ok(&scratch, "0.99.0");
        scratch.commit("chore(release): bump version to 0.99.0");
        scratch.tag("v0.99.0");
        scratch.commit("fix(engine): stop the worker after a resume\n\nRelease-Note: A note");
        bump_ok(&scratch, "1.0.0");
        scratch.commit("chore(release): bump version to 1.0.0");
        scratch.tag("v1.0.0");
        let want = if own_text {
            notes(FIRST_STABLE)
        } else {
            ["Stop the worker after a resume", "A note"]
                .map(str::to_owned)
                .to_vec()
        };
        assert_eq!(items(&scratch.read(&LUMEN.metainfo()), "1.0.0"), want);

        // The next release is an ordinary one again.
        scratch.commit("fix(view): clamp the clock offsets");
        bump_ok(&scratch, "1.0.1");
        assert_eq!(
            items(&scratch.read(&LUMEN.metainfo()), "1.0.1"),
            ["Clamp the clock offsets"]
        );
    }
}

/// An application that replaces none: no legacy floor, an empty `<releases>`, and any first version.
#[test]
fn an_application_without_a_legacy_starts_anywhere() {
    let scratch = uncommitted(ANVIL);
    scratch.commit("chore(repo): initial commit");
    for (version, want) in [
        ("0.1.0", &["0.1.0"][..]),
        // Never tagged, so the next bump drops it.
        ("0.1.1", &["0.1.1"]),
    ] {
        let run = bump(&scratch, version);
        assert!(run.success, "{}", run.text);
        assert!(
            run.text.contains(&format!("anvil is at {version}")),
            "{}",
            run.text
        );
        let metainfo = scratch.read(&ANVIL.metainfo());
        assert_eq!(versions(&metainfo), want);
        assert_eq!(items(&metainfo, version), ["Initial release"]);
        scratch.commit("chore(release): bump version");
    }
}

/// The legacy entries stay by `LEGACY_FLOOR`: without it nothing says that they were published.
#[test]
fn the_legacy_floor_is_what_keeps_the_legacy_entries() {
    let scratch = workspace(false);
    bump_ok(&scratch, "0.99.0");
    assert_eq!(
        versions(&scratch.read(&LUMEN.metainfo())),
        with_legacy(&["0.99.0"])
    );

    let scratch = workspace(false);
    scratch.write(CONF, &LUMEN.read(CONF).replace("LEGACY_FLOOR=0.7.6\n", ""));
    scratch.commit("chore(release): no floor");
    let run = bump(&scratch, "0.99.0");
    assert!(run.success, "{}", run.text);
    assert_eq!(versions(&scratch.read(&LUMEN.metainfo())), ["0.99.0"]);
}

#[test]
fn notes_come_from_feat_and_fix_and_unpublished_entries_go() {
    let scratch = workspace(true);
    bump_ok(&scratch, "0.99.0");
    scratch.commit("chore(release): bump version to 0.99.0");
    scratch.tag("v0.99.0");

    scratch.commit("feat(run-view): add a <blink> & \"pulse\" editor");
    scratch.commit("chore(deps): bump something");
    scratch.commit("fix(engine)!: reopen the device after resume");
    scratch.commit("docs(readme): words");
    scratch.commit("refactor(engine): a fix: nothing ships");
    bump_ok(&scratch, "0.99.1");
    let metainfo = scratch.read(METAINFO);
    assert_eq!(versions(&metainfo), with_legacy(&["0.99.1", "0.99.0"]));
    assert_eq!(
        items(&metainfo, "0.99.1"),
        [
            "Add a &lt;blink&gt; &amp; &quot;pulse&quot; editor",
            "Reopen the device after resume",
        ],
    );

    // 0.99.1 is merged, its gate fails, it is never tagged: the next bump drops its entry and
    // lists its changes again.
    scratch.commit("chore(release): bump version to 0.99.1");
    scratch.commit("fix(run-view): clamp clock offsets");
    bump_ok(&scratch, "0.99.2");
    let metainfo = scratch.read(METAINFO);
    assert_eq!(versions(&metainfo), with_legacy(&["0.99.2", "0.99.0"]));
    assert_eq!(
        items(&metainfo, "0.99.2"),
        [
            "Add a &lt;blink&gt; &amp; &quot;pulse&quot; editor",
            "Reopen the device after resume",
            "Clamp clock offsets",
        ],
    );
    assert_eq!(
        items(&metainfo, "0.99.0").len(),
        2,
        "the published 0.99.0 stays"
    );

    // A `Release-Note:` trailer adds its value after the subjects, on any type of commit; the
    // commits without one add nothing.
    scratch.commit("chore(release): bump version to 0.99.2");
    scratch.tag("v0.99.2");
    scratch.commit(
        "feat(history): add control names\n\nThe body.\n\nRelease-Note: Profiles saved here <need> 1.1 & up",
    );
    scratch.commit("fix(run-view): hold wheel notches");
    scratch.commit("docs(history): words\n\nRelease-Note: A second\n note, folded");
    bump_ok(&scratch, "0.99.3");
    assert_eq!(
        items(&scratch.read(METAINFO), "0.99.3"),
        [
            "Add control names",
            "Hold wheel notches",
            "Profiles saved here &lt;need&gt; 1.1 &amp; up",
            "A second note, folded",
        ],
    );

    // Nothing that ships since the last tag: a maintenance entry.
    scratch.commit("chore(release): bump version to 0.99.3");
    scratch.tag("v0.99.3");
    scratch.commit("chore(deps): bump something else");
    bump_ok(&scratch, "0.99.4");
    assert_eq!(
        items(&scratch.read(METAINFO), "0.99.4"),
        ["Maintenance release"]
    );
}

/// Each refusal fails and leaves the tree as it was.
fn refused(scratch: &Scratch, version: &str, env: &[(&str, &str)], reason: &str) {
    let before = scratch.status();
    let mut all_env = vec![("SOURCE_DATE_EPOCH", EPOCH)];
    let cargo = cargo_binary();
    if !env.iter().any(|(name, _)| *name == "CARGO") {
        all_env.push(("CARGO", &cargo));
    }
    all_env.extend_from_slice(env);
    let run = scratch.run(SCRIPT, &[version], &all_env);
    assert!(
        !run.success,
        "{version} was accepted, want refused ({reason}):\n{}",
        run.text
    );
    assert!(
        run.text.contains(reason),
        "{version}: want '{reason}', got:\n{}",
        run.text
    );
    assert_eq!(
        scratch.status(),
        before,
        "{version}: the refusal changed the tree"
    );
}

#[test]
fn refusals_leave_the_tree_unchanged() {
    let scratch = workspace(true);
    for (version, reason) in [
        ("0.7.6", "not higher than the highest release, 0.7.6"),
        ("0.7.0", "not higher than the highest release, 0.7.6"),
        ("0.5.0", "not higher than the highest release, 0.7.6"),
        ("1.2", "must be X.Y.Z"),
        ("v0.99.0", "must be X.Y.Z"),
        ("0.99.0-rc1", "must be X.Y.Z"),
        ("01.0.0", "must be X.Y.Z"),
        ("", "must be X.Y.Z"),
    ] {
        refused(&scratch, version, &[], reason);
    }

    // A failure after writing (here cargo itself) restores the four files.
    refused(&scratch, "0.99.0", &[("CARGO", "false")], "restored");

    // An uncommitted change to one of the four files.
    scratch.write("meson.build", &(scratch.read("meson.build") + "# local\n"));
    refused(&scratch, "0.99.0", &[], "must have no uncommitted changes");
    scratch.git(&["checkout", "--", "meson.build"]);

    // Lower than, or equal to, a v tag.
    scratch.tag("v0.99.5");
    refused(
        &scratch,
        "0.99.4",
        &[],
        "not higher than the highest release, 0.99.5",
    );
    refused(
        &scratch,
        "0.99.5",
        &[],
        "not higher than the highest release, 0.99.5",
    );
}

#[test]
fn an_unrelated_change_is_refused_before_and_after_the_write() {
    // Before: a tracked file outside the four has an uncommitted change.
    let scratch = workspace(true);
    scratch.write("src/lib.rs", "// local\n");
    refused(&scratch, "0.99.0", &[], "must have no uncommitted changes");
    assert_eq!(scratch.read("src/lib.rs"), "// local\n");

    // After: the resolve changes another tracked file (a cargo that touches src/lib.rs).
    let scratch = workspace(true);
    let wrapper_dir =
        tempfile::tempdir().unwrap_or_else(|error| panic!("wrapper directory: {error}"));
    let wrapper = wrapper_dir.path().join("cargo");
    std::fs::write(
        &wrapper,
        format!(
            "#!/bin/sh\necho '// touched' >> src/lib.rs\nexec '{}' \"$@\"\n",
            cargo_binary()
        ),
    )
    .unwrap_or_else(|error| panic!("write the cargo wrapper: {error}"));
    std::fs::set_permissions(
        &wrapper,
        std::os::unix::fs::PermissionsExt::from_mode(0o755),
    )
    .unwrap_or_else(|error| panic!("make the cargo wrapper executable: {error}"));
    let wrapper = wrapper.to_string_lossy().into_owned();
    refused(
        &scratch,
        "0.99.0",
        &[("CARGO", &wrapper)],
        "expected Cargo.lock Cargo.toml",
    );
    assert!(
        scratch.read("src/lib.rs").is_empty(),
        "src/lib.rs is not restored"
    );
}

/// A file git cannot restore, or a copy into a symlink, could not be undone.
#[test]
fn a_file_that_could_not_be_restored_is_refused_before_the_write() {
    let scratch = workspace(true);
    scratch.git(&["rm", "--cached", "--quiet", "meson.build"]);
    scratch.git(&["commit", "--quiet", "-m", "build(meson): leave it out"]);
    refused(
        &scratch,
        "0.99.0",
        &[],
        "must be a regular file that git tracks",
    );

    let scratch = workspace(true);
    let text = scratch.read("meson.build");
    scratch.write("other.build", &text);
    std::fs::remove_file(scratch.join("meson.build")).unwrap_or_else(|error| panic!("{error}"));
    std::os::unix::fs::symlink("other.build", scratch.join("meson.build"))
        .unwrap_or_else(|error| panic!("{error}"));
    scratch.commit("build(meson): link meson.build");
    refused(
        &scratch,
        "0.99.0",
        &[],
        "must be a regular file that git tracks",
    );
    assert_eq!(scratch.read("other.build"), text);
}

#[test]
fn a_lock_that_loses_a_package_is_refused() {
    let scratch = workspace(true);
    let lock = scratch.read("Cargo.lock");
    scratch.write(
        "Cargo.lock",
        &format!("{lock}\n[[package]]\nname = \"unused\"\nversion = \"0.1.0\"\n"),
    );
    scratch.commit("chore(deps): a package nothing uses");
    refused(
        &scratch,
        "0.99.0",
        &[],
        "changed more than the root package's version",
    );
}

#[test]
fn a_lock_that_moves_more_than_lumen_is_refused() {
    // Cargo.lock says engine is 0.0.1, its manifest 0.0.0: the resolve rewrites both entries.
    let scratch = workspace(true);
    let lock = scratch.read("Cargo.lock");
    let stale = lock.replacen(
        "name = \"engine\"\nversion = \"0.0.0\"",
        "name = \"engine\"\nversion = \"0.0.1\"",
        1,
    );
    assert_ne!(
        stale, lock,
        "the scratch Cargo.lock has no engine entry to make stale"
    );
    scratch.write("Cargo.lock", &stale);
    scratch.commit("chore(deps): a stale lock");
    refused(
        &scratch,
        "0.99.0",
        &[],
        "changed more than the root package's version",
    );
    assert_eq!(
        locked(&scratch, "engine"),
        "0.0.1",
        "Cargo.lock is not restored"
    );
}

#[test]
fn the_legacy_floor_holds_without_the_legacy_tags() {
    let scratch = workspace(false);
    refused(
        &scratch,
        "0.7.6",
        &[],
        "not higher than the highest release, 0.7.6",
    );
    bump_ok(&scratch, "0.7.8");
}

#[test]
fn the_carried_version_is_a_floor() {
    let scratch = workspace(true);
    bump_ok(&scratch, "0.99.3");
    scratch.commit("chore(release): bump version to 0.99.3");
    refused(
        &scratch,
        "0.99.3",
        &[],
        "not higher than the version Cargo.toml carries, 0.99.3",
    );
    refused(
        &scratch,
        "0.99.2",
        &[],
        "not higher than the version Cargo.toml carries, 0.99.3",
    );
}
