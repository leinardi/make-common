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

//! `scripts/flathub-manifest.sh` on the two applications and on altered copies of them: the payload
//! holds the manifest, with the application's `dir` source turned into the tagged git source and
//! nothing else changed, and exactly the files it refers to, byte for byte at the same relative
//! paths; a missing file, a path leading outside the payload, a local source, a manifest it cannot
//! migrate unambiguously, a malformed tag or commit and a payload directory in use are refused, and
//! a refusal leaves no payload behind.

use std::fs;
use std::os::unix::fs::PermissionsExt;

use release_scripts_tests::app::{ANVIL, App, LUMEN, files_under};
use release_scripts_tests::scratch::{Run, Scratch};
use serde_json::{Value, json};

const SCRIPT: &str = "scripts/flathub-manifest.sh";
const STABLE: &str = "build-aux/org.example.Anvil.json";
const TAG: &str = "v0.99.0";
const COMMIT: &str = "0123456789abcdef0123456789abcdef01234567";
const PAYLOAD: &str = "payload";

/// A stand-in for the generated cargo-sources.json, which git does not keep.
const CARGO_SOURCES: &str = r#"[{"type": "archive", "url": "https://example.org/a.crate", "sha256": "00", "dest": "cargo/vendor/a"}]"#;

fn parse(json: &str) -> Value {
    serde_json::from_str(json).unwrap_or_else(|error| panic!("parse {json}: {error}"))
}

/// A checkout of `app` with its generated cargo-sources.json.
fn tree(app: App) -> Scratch {
    let scratch = app.checkout();
    scratch.write("build-aux/cargo-sources.json", CARGO_SOURCES);
    scratch
}

fn run(scratch: &Scratch, args: &[&str]) -> Run {
    scratch.run(SCRIPT, args, &[])
}

fn run_stable(scratch: &Scratch) -> Run {
    run(scratch, &[STABLE, TAG, COMMIT, PAYLOAD])
}

/// The index of the application's own module: module files come first, as strings.
fn app_index(manifest: &Value, module: &str) -> usize {
    manifest["modules"]
        .as_array()
        .and_then(|modules| {
            modules
                .iter()
                .position(|entry| entry["name"].as_str() == Some(module))
        })
        .unwrap_or_else(|| panic!("the manifest has no {module} module"))
}

/// Every `dir` source anywhere in `value`.
fn dir_sources(value: &Value) -> usize {
    match value {
        Value::Object(map) => {
            let own = usize::from(map.get("type").and_then(Value::as_str) == Some("dir"));
            own + map.values().map(dir_sources).sum::<usize>()
        }
        Value::Array(items) => items.iter().map(dir_sources).sum(),
        Value::Null | Value::Bool(_) | Value::Number(_) | Value::String(_) => 0,
    }
}

#[test]
fn the_stable_manifest_becomes_a_self_contained_payload() {
    for (app, referred) in [
        (LUMEN, &[][..]),
        (
            ANVIL,
            &[
                "modules/eigen.json",
                "modules/hammer.json",
                "patches/hammer/one.patch",
                "patches/hammer/two.patch",
            ],
        ),
    ] {
        let scratch = tree(app);
        let stable = app.manifest();
        // An empty directory may be there already.
        if app.module == ANVIL.module {
            fs::create_dir(scratch.join(PAYLOAD)).unwrap();
        }
        let result = run(&scratch, &[&stable, TAG, COMMIT, PAYLOAD]);
        assert!(result.success, "refused, want a payload:\n{}", result.text);
        let mode = fs::metadata(scratch.join(PAYLOAD)).unwrap().permissions();
        assert_eq!(
            mode.mode() & 0o777,
            fs::metadata(scratch.join("build-aux"))
                .unwrap()
                .permissions()
                .mode()
                & 0o777,
            "the payload keeps the staging directory's private mode"
        );

        let manifest = format!("{}.json", app.id);
        let mut want: Vec<&str> = vec!["cargo-sources.json", &manifest];
        want.extend(referred);
        want.sort_unstable();
        assert_eq!(files_under(&scratch.join(PAYLOAD)), want, "{}", app.id);
        for file in referred {
            assert_eq!(
                scratch.read(&format!("{PAYLOAD}/{file}")),
                app.read(&format!("build-aux/{file}")),
                "{file} is not the tree's"
            );
        }
        assert_eq!(
            scratch.read(&format!("{PAYLOAD}/cargo-sources.json")),
            CARGO_SOURCES
        );

        let input = parse(&app.read(&stable));
        let written = scratch.read(&format!("{PAYLOAD}/{manifest}"));
        assert_eq!(dir_sources(&input), 1, "it builds from one dir source");
        let mut expected = input;
        let index = app_index(&expected, app.module);
        expected["modules"][index]["sources"][0] = json!({
            "type": "git",
            "url": format!("https://github.com/example/{}.git", app.module),
            "tag": TAG,
            "commit": COMMIT,
            "disable-submodules": true,
        });
        assert_eq!(
            parse(&written),
            expected,
            "anything but the application's source changed"
        );
        assert!(
            written.contains("\n    \"id\""),
            "the manifest is not indented with four spaces"
        );
    }
}

/// The script fails, says `reason`, and leaves no payload and no staging directory.
fn refused(scratch: &Scratch, args: &[&str], case: &str, reason: &str) {
    let result = run(scratch, args);
    assert!(
        !result.success,
        "{case}: written, want refused:\n{}",
        result.text
    );
    assert!(
        result.text.contains(reason),
        "{case}: want '{reason}', got:\n{}",
        result.text
    );
    let left: Vec<String> = fs::read_dir(scratch.path())
        .unwrap_or_else(|error| panic!("{error}"))
        .filter_map(Result::ok)
        .map(|entry| entry.file_name().to_string_lossy().into_owned())
        .filter(|name| name.starts_with(PAYLOAD))
        .collect();
    assert!(left.is_empty(), "{case}: left {left:?}");
}

/// A tree whose stable manifest, or one of its files, `change` altered.
fn altered(file: &str, change: &dyn Fn(&mut Value)) -> Scratch {
    let scratch = tree(ANVIL);
    let mut value = parse(&scratch.read(file));
    change(&mut value);
    let json = value.to_string();
    scratch.write(file, &json);
    scratch
}

const HAMMER: &str = "build-aux/modules/hammer.json";

/// Sets the first patch path of the Hammer module to `path`.
fn hammer_patch(path: &'static str) -> Scratch {
    altered(HAMMER, &|module| {
        for source in module["sources"].as_array_mut().into_iter().flatten() {
            if source["type"].as_str() == Some("patch") {
                source["paths"][0] = path.into();
            }
        }
    })
}

/// The patches of a source list count even when the list is also a plain file of the build.
#[test]
fn a_file_named_twice_is_still_read_as_json() {
    let scratch = altered(HAMMER, &|module| {
        if let Some(sources) = module["sources"].as_array_mut() {
            sources.insert(0, parse(r#"{"type": "file", "path": "extra.json"}"#));
            sources.push("extra.json".into());
        }
    });
    scratch.write(
        "build-aux/modules/extra.json",
        r#"[{"type": "patch", "path": "../patches/extra.patch"}]"#,
    );
    scratch.write("build-aux/patches/extra.patch", "a patch\n");
    let run = run_stable(&scratch);
    assert!(run.success, "{}", run.text);
    assert_eq!(
        scratch.read(&format!("{PAYLOAD}/patches/extra.patch")),
        "a patch\n"
    );
}

#[test]
fn a_payload_that_would_be_incomplete_or_leak_is_refused() {
    // A patch the module names is missing.
    let missing = tree(ANVIL);
    fs::remove_file(missing.join("build-aux/patches/hammer/two.patch"))
        .unwrap_or_else(|error| panic!("{error}"));
    refused(
        &missing,
        &[STABLE, TAG, COMMIT, PAYLOAD],
        "a missing patch",
        "does not exist",
    );

    // A patch above the manifest's directory, which exists.
    let above = hammer_patch("../../outside.patch");
    above.write("outside.patch", "a patch\n");
    refused(
        &above,
        &[STABLE, TAG, COMMIT, PAYLOAD],
        "a path above the manifest",
        "outside the payload",
    );

    // Files flathub-release.sh refuses in a payload: refused here, before the release is tagged.
    for path in [
        "../launcher.sh",
        "../extra/launcher.sh",
        "../patches/.hidden.patch",
        "../patches/a b.patch",
    ] {
        let misplaced = hammer_patch(path);
        misplaced.write(&format!("build-aux/modules/{path}"), "there\n");
        refused(
            &misplaced,
            &[STABLE, TAG, COMMIT, PAYLOAD],
            path,
            "which a payload cannot hold",
        );
    }

    // An absolute path.
    let absolute = hammer_patch("/etc/hostname");
    refused(
        &absolute,
        &[STABLE, TAG, COMMIT, PAYLOAD],
        "an absolute path",
        "outside the payload",
    );

    // A module file outside the payload.
    let module_outside = altered(STABLE, &|manifest| {
        manifest["modules"][0] = "../outside.json".into();
    });
    module_outside.write("outside.json", "{\"name\": \"outside\"}");
    refused(
        &module_outside,
        &[STABLE, TAG, COMMIT, PAYLOAD],
        "a module file above the manifest",
        "outside the payload",
    );

    // A symlink, which the payload would hold under another name than the manifest's.
    let linked = altered(STABLE, &|manifest| {
        manifest["modules"][0] = "modules/alias.json".into();
    });
    std::os::unix::fs::symlink("hammer.json", linked.join("build-aux/modules/alias.json"))
        .unwrap_or_else(|error| panic!("{error}"));
    refused(
        &linked,
        &[STABLE, TAG, COMMIT, PAYLOAD],
        "a symlink",
        "is a symlink or behind one",
    );

    // Empty files, which hold nothing to refuse.
    for (file, reason) in [
        (STABLE, "could not migrate"),
        (HAMMER, "does not hold one JSON document"),
    ] {
        let empty = tree(ANVIL);
        empty.write(file, "");
        refused(&empty, &[STABLE, TAG, COMMIT, PAYLOAD], file, reason);
    }

    // A local source left in a module file: a directory Flathub's builder does not have.
    let local = altered(HAMMER, &|module| {
        if let Some(sources) = module["sources"].as_array_mut() {
            sources.push(parse(r#"{"type": "dir", "path": "../.."}"#));
        }
    });
    refused(
        &local,
        &[STABLE, TAG, COMMIT, PAYLOAD],
        "a dir source in a module",
        "local source",
    );
}

#[test]
fn a_git_source_of_the_application_itself_is_refused() {
    let app = app_index(&parse(&ANVIL.read(STABLE)), ANVIL.module);
    // Its own repository beside the dir source, with and without the suffix, would be cloned twice.
    let released = {
        let scratch = tree(ANVIL);
        assert!(run_stable(&scratch).success, "the fixture is accepted");
        let payload = parse(&scratch.read(&format!("{PAYLOAD}/{}.json", ANVIL.id)));
        payload["modules"][app]["sources"]
            .as_array()
            .and_then(|sources| {
                sources
                    .iter()
                    .find(|source| source["type"].as_str() == Some("git") && source["tag"] == TAG)
            })
            .cloned()
            .unwrap_or_else(|| panic!("the released git source"))
    };
    let with_source = |url: &str| {
        altered(STABLE, &|manifest| {
            let mut source = released.clone();
            source["url"] = url.into();
            if let Some(sources) = manifest["modules"][app]["sources"].as_array_mut() {
                sources.push(source);
            }
        })
    };
    let own_url = released["url"].as_str().unwrap_or_default();
    let second_git = with_source(own_url);
    let second_git_bare = with_source(own_url.trim_end_matches(".git"));
    for (case, scratch, reason) in [
        (
            "a git source of its own",
            &second_git,
            "already has a git source",
        ),
        (
            "a git source of its own without .git",
            &second_git_bare,
            "already has a git source",
        ),
    ] {
        refused(scratch, &[STABLE, TAG, COMMIT, PAYLOAD], case, reason);
    }
}

#[test]
fn ambiguous_manifests_and_malformed_inputs_are_refused() {
    let app = app_index(&parse(&ANVIL.read(STABLE)), ANVIL.module);
    let dir_of = |manifest: &Value| {
        manifest["modules"][app]["sources"]
            .as_array()
            .and_then(|sources| {
                sources
                    .iter()
                    .find(|source| source["type"].as_str() == Some("dir"))
            })
            .cloned()
            .unwrap_or_else(|| panic!("a dir source"))
    };
    let second_dir = altered(STABLE, &|manifest| {
        let dir = dir_of(manifest);
        if let Some(sources) = manifest["modules"][app]["sources"].as_array_mut() {
            sources.push(dir);
        }
    });
    let no_dir = altered(STABLE, &|manifest| {
        if let Some(sources) = manifest["modules"][app]["sources"].as_array_mut() {
            sources.retain(|source| source["type"].as_str() != Some("dir"));
        }
    });
    let renamed = altered(STABLE, &|manifest| {
        manifest["modules"][app]["name"] = "app".into();
    });
    let two_apps = altered(STABLE, &|manifest| {
        let module = manifest["modules"][app].clone();
        if let Some(modules) = manifest["modules"].as_array_mut() {
            modules.push(module);
        }
    });
    for (case, scratch, reason) in [
        ("two dir sources", &second_dir, "2 dir sources"),
        ("no dir source", &no_dir, "0 dir sources"),
        ("no anvil module", &renamed, "0 anvil modules"),
        ("two anvil modules", &two_apps, "2 anvil modules"),
    ] {
        refused(scratch, &[STABLE, TAG, COMMIT, PAYLOAD], case, reason);
    }

    let scratch = tree(ANVIL);
    for (case, args, reason) in [
        (
            "a tag without v",
            [STABLE, "0.99.0", COMMIT, PAYLOAD],
            "must be vX.Y.Z",
        ),
        (
            "a pre-release tag",
            [STABLE, "v0.99.0-rc.1", COMMIT, PAYLOAD],
            "must be vX.Y.Z",
        ),
        (
            "a short commit",
            [STABLE, TAG, "0123456", PAYLOAD],
            "full 40-hex",
        ),
    ] {
        refused(&scratch, &args, case, reason);
    }
    scratch.write(&format!("{PAYLOAD}/stale"), "left over\n");
    let result = run_stable(&scratch);
    assert!(
        !result.success,
        "a payload directory in use: written, want refused:\n{}",
        result.text
    );
    assert!(
        result.text.contains("not an empty directory"),
        "{}",
        result.text
    );
    assert_eq!(
        scratch.read(&format!("{PAYLOAD}/stale")),
        "left over\n",
        "the old payload was touched"
    );
}
