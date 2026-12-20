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

//! `scripts/release-policy.sh` in scratch repositories: before a tag of major 1 an omitted version is
//! refused whatever the commits since the last tag would make svu derive, and an explicit one must be
//! in the `PRE_STABLE` range or the `FIRST_STABLE` of the application's release.conf; from `v1.0.0` on an
//! omitted version is allowed. Every refusal has an accepted case next to it.

use release_scripts_tests::app::{ANVIL, App, LUMEN};
use release_scripts_tests::scratch::Scratch;

const SCRIPT: &str = "scripts/release-policy.sh";

/// A checkout of `app` with the legacy tags, `v0.99.0`, and `tags` on later commits.
fn history(app: App, tags: &[&str]) -> Scratch {
    let scratch = app.checkout();
    scratch.commit("chore(repo): initial commit");
    for tag in ["0.7.6", "0.7.7", "v0.99.0"].iter().chain(tags) {
        scratch.commit(&format!("chore(release): {tag}"));
        scratch.tag(tag);
    }
    scratch
}

fn check(scratch: &Scratch, case: &str, version: Option<&str>, want: Result<(), &str>) {
    let args: Vec<&str> = version.into_iter().collect();
    let run = scratch.run(SCRIPT, &args, &[]);
    match want {
        Ok(()) => assert!(run.success, "{case}: refused, want accepted:\n{}", run.text),
        Err(reason) => {
            assert!(
                !run.success,
                "{case}: accepted, want refused:\n{}",
                run.text
            );
            assert!(
                run.text.contains(reason),
                "{case}: want '{reason}', got:\n{}",
                run.text
            );
        }
    }
}

const EXPLICIT: &str = "give the version explicitly before 1.0.0";

#[test]
fn before_one_zero_the_version_is_explicit() {
    let scratch = history(LUMEN, &[]);
    scratch.commit("feat(run-view): svu would make this 0.100.0");
    check(&scratch, "omitted, with a feat", None, Err(EXPLICIT));
    check(&scratch, "empty, with a feat", Some(""), Err(EXPLICIT));
    scratch.commit("feat(engine)!: svu would make this 1.0.0");
    check(
        &scratch,
        "omitted, with a breaking change",
        None,
        Err(EXPLICIT),
    );

    for version in ["0.99.1", "v0.99.1", "0.99.10", "1.0.0", "v1.0.0"] {
        check(&scratch, version, Some(version), Ok(()));
    }
    for version in [
        "0.100.0", "1.0.1", "1.1.0", "2.0.0", "0.98.0", "0.7.7", "0.9.99", "0.990.0",
    ] {
        check(
            &scratch,
            version,
            Some(version),
            Err("must be 0.99.x or 1.0.0"),
        );
    }
    for version in ["1.2", "v0.99.1-rc.1", "0.99.01", "vv0.99.1", "V0.99.1"] {
        check(
            &scratch,
            version,
            Some(version),
            Err("must be X.Y.Z or vX.Y.Z"),
        );
    }
}

/// `PRE_STABLE=0` allows every 0.x.y, and `FIRST_STABLE=1.0.x` the patch that replaces a 1.0.0.
#[test]
fn the_ranges_are_the_applications() {
    let scratch = history(ANVIL, &[]);
    check(&scratch, "omitted", None, Err(EXPLICIT));
    for version in ["0.1.0", "0.2.13", "v0.100.0", "1.0.0", "1.0.1", "v1.0.12"] {
        check(&scratch, version, Some(version), Ok(()));
    }
    for version in ["1.1.0", "2.0.0", "10.0.0"] {
        check(
            &scratch,
            version,
            Some(version),
            Err("must be 0.x.y or 1.0.x"),
        );
    }
}

#[test]
fn only_a_strict_v_tag_ends_the_development_builds() {
    for tag in ["1.0.0", "v1.0.0-rc.1", "v01.0.0", "release-1.0.0"] {
        let scratch = history(LUMEN, &[tag]);
        scratch.commit("feat(run-view): a feature");
        check(
            &scratch,
            &format!("omitted, after the tag {tag}"),
            None,
            Err(EXPLICIT),
        );
    }
}

#[test]
fn from_one_zero_on_svu_may_derive_it() {
    for tag in ["v1.0.0", "v2.3.4"] {
        let scratch = history(LUMEN, &[tag]);
        scratch.commit("feat(run-view): a feature");
        check(&scratch, &format!("omitted, after {tag}"), None, Ok(()));
        check(&scratch, &format!("empty, after {tag}"), Some(""), Ok(()));
        check(
            &scratch,
            &format!("explicit, after {tag}"),
            Some("3.0.0"),
            Ok(()),
        );
        check(
            &scratch,
            &format!("malformed, after {tag}"),
            Some("3.0"),
            Err("must be X.Y.Z or vX.Y.Z"),
        );
    }
}
