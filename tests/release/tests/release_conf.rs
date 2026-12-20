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

//! `scripts/release-conf.sh` on the two applications and on altered copies of their
//! `build-aux/release.conf`: it prints what the file says, and refuses anything a typo could leave in
//! it, as does every script that reads it.

use release_scripts_tests::app::{ANVIL, CONF, LUMEN};

const SCRIPT: &str = "scripts/release-conf.sh";

#[test]
fn the_file_is_read_as_it_is() {
    for (app, floor) in [(LUMEN, "0.7.6"), (ANVIL, "")] {
        // What the environment holds never counts.
        let run = app
            .checkout()
            .run(SCRIPT, &[], &[("LEGACY_FLOOR", "9.9.9"), ("MODULE", "x")]);
        assert!(run.success, "{}", run.text);
        let mut want: Vec<String> = app
            .read(CONF)
            .lines()
            .filter(|line| !line.starts_with('#') && !line.starts_with("LEGACY_FLOOR="))
            .map(str::to_owned)
            .collect();
        want.push(format!("LEGACY_FLOOR={floor}"));
        assert_eq!(run.text.lines().collect::<Vec<_>>(), want);
    }
}

#[test]
fn a_malformed_file_is_refused() {
    let good = LUMEN.read(CONF);
    for (from, to, reason) in [
        ("MODULE=lumen\n", "", "does not set MODULE"),
        ("FIRST_STABLE=1.0.0\n", "", "does not set FIRST_STABLE"),
        ("PRE_STABLE=", "PRESTABLE=", "unknown key PRESTABLE"),
        (
            "MODULE=lumen",
            "MODULE=lumen\nMODULE=lumen",
            "MODULE is set twice",
        ),
        ("MODULE=lumen", "MODULE = lumen", "not a KEY=value line"),
        ("MODULE=lumen", "MODULE=\"lumen\"", "not a KEY=value line"),
        ("MODULE=lumen", "MODULE=lumen # it", "not a KEY=value line"),
        ("MODULE=lumen", "MODULE=lumen ", "not a KEY=value line"),
        ("MODULE=lumen", "MODULE=lumen\r", "not a KEY=value line"),
        ("MODULE=lumen", "MODULE=$(id)", "not a KEY=value line"),
        (
            "MODULE=lumen",
            "export MODULE=lumen",
            "not a KEY=value line",
        ),
        ("MODULE=lumen", "MODULE=", "not a KEY=value line"),
        ("MODULE=lumen", "MODULE=Lumen", "MODULE cannot be 'Lumen'"),
        ("=org.example.Lumen", "=lumen", "APP_ID cannot be 'lumen'"),
        (
            "=example/lumen",
            "=example",
            "REPOSITORY cannot be 'example'",
        ),
        ("=beta", "=stable", "FLATHUB_BASE cannot be 'stable'"),
        ("=0.99\n", "=0.99.x\n", "PRE_STABLE cannot be '0.99.x'"),
        ("=1.0.0", "=1.x", "FIRST_STABLE cannot be '1.x'"),
        ("=0.7.6", "=0.7", "LEGACY_FLOOR cannot be '0.7'"),
    ] {
        let altered = good.replace(from, to);
        assert_ne!(altered, good, "{from:?} is gone");
        let scratch = LUMEN.checkout();
        scratch.write(CONF, &altered);
        scratch.commit("chore(repo): initial commit");
        for (script, args) in [
            (SCRIPT, &[][..]),
            ("scripts/app-release-bump.sh", &["0.99.0"]),
            ("scripts/flathub-manifest.sh", &["a", "b", "c", "d"]),
            ("scripts/flathub-release.sh", &["merge", "beta"]),
            ("scripts/release-policy.sh", &["0.99.0"]),
            ("scripts/release.sh", &["0.99.0"]),
        ] {
            let run = scratch.run(script, args, &[]);
            assert!(!run.success, "{script} read {to:?}:\n{}", run.text);
            assert!(run.text.contains(reason), "{script} {to:?}: {}", run.text);
        }
    }
}

#[test]
fn a_missing_file_is_refused_and_a_last_line_without_a_newline_is_read() {
    let scratch = LUMEN.checkout();
    scratch.write(CONF, LUMEN.read(CONF).trim_end());
    let run = scratch.run(SCRIPT, &[], &[]);
    assert!(run.text.contains("LEGACY_FLOOR=0.7.6"), "{}", run.text);

    std::fs::remove_file(scratch.join(CONF)).unwrap_or_else(|error| panic!("{CONF}: {error}"));
    let run = scratch.run(SCRIPT, &[], &[]);
    assert!(!run.success, "{}", run.text);
    assert!(run.text.contains("does not exist"), "{}", run.text);
}
