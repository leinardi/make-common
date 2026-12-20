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

//! The two applications the scripts run on, each a directory of `fixtures/` holding what the scripts
//! read of one: Lumen has a single manifest, releases to Flathub's beta first and replaces an older
//! application; Anvil builds module files with patches, has 0.x releases of its own and waits for its
//! first submission to Flathub.

use std::fs;
use std::path::{Path, PathBuf};

use crate::scratch::Scratch;

/// Every file a consumer lists in `MK_COMMON_SCRIPTS` for these releases.
pub const SCRIPTS: [&str; 7] = [
    "app-release-bump.sh",
    "flathub-manifest.sh",
    "flathub-refs.jq",
    "flathub-release.sh",
    "release-conf.sh",
    "release-policy.sh",
    "release.sh",
];
/// Where the scripts read which application they work on.
pub const CONF: &str = "build-aux/release.conf";
/// Committed while the Flathub repository does not exist yet.
pub const FIRST_SUBMISSION: &str = "build-aux/flathub/first-submission";

/// One of the applications of `fixtures/`.
#[derive(Clone, Copy, Debug)]
pub struct App {
    /// Its directory, its Cargo package and its Flatpak module.
    pub module: &'static str,
    /// Its application ID.
    pub id: &'static str,
}

pub const LUMEN: App = App {
    module: "lumen",
    id: "org.example.Lumen",
};
pub const ANVIL: App = App {
    module: "anvil",
    id: "org.example.Anvil",
};

impl App {
    /// Reads a file of the application.
    ///
    /// # Panics
    ///
    /// It cannot be read.
    #[must_use]
    pub fn read(&self, relative: &str) -> String {
        read(&self.directory().join(relative))
    }

    /// Every file of the application, as slash-separated paths, sorted.
    ///
    /// # Panics
    ///
    /// Its directory cannot be read.
    #[must_use]
    pub fn files(&self) -> Vec<String> {
        files_under(&self.directory())
    }

    /// An uncommitted checkout: the application's files and the scripts, without the
    /// first-submission marker.
    #[must_use]
    pub fn checkout(&self) -> Scratch {
        let scratch = Scratch::new();
        for script in SCRIPTS {
            let relative = format!("scripts/{script}");
            scratch.write_script(&relative, &read(&root().join(&relative)));
        }
        for file in self.files().iter().filter(|file| *file != FIRST_SUBMISSION) {
            scratch.write(file, &self.read(file));
        }
        scratch
    }

    /// The path of its stable manifest.
    #[must_use]
    pub fn manifest(&self) -> String {
        format!("build-aux/{}.json", self.id)
    }

    /// The path of its metainfo.
    #[must_use]
    pub fn metainfo(&self) -> String {
        format!("data/{}.metainfo.xml.in.in", self.id)
    }

    fn directory(&self) -> PathBuf {
        Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("fixtures")
            .join(self.module)
    }
}

/// The regular files under `directory`, as slash-separated paths relative to it, sorted.
///
/// # Panics
///
/// A directory cannot be read.
#[must_use]
pub fn files_under(directory: &Path) -> Vec<String> {
    let mut found = Vec::new();
    let mut pending = vec![directory.to_path_buf()];
    while let Some(current) = pending.pop() {
        let entries = fs::read_dir(&current)
            .unwrap_or_else(|error| panic!("list {}: {error}", current.display()));
        for entry in entries {
            let path = entry
                .unwrap_or_else(|error| panic!("list {}: {error}", current.display()))
                .path();
            if path.is_dir() {
                pending.push(path);
            } else {
                let relative = path
                    .strip_prefix(directory)
                    .unwrap_or_else(|error| panic!("{}: {error}", path.display()));
                found.push(relative.to_string_lossy().into_owned());
            }
        }
    }
    found.sort();
    found
}

/// The root of this repository: the crate sits two levels below it.
fn root() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../..")
}

fn read(path: &Path) -> String {
    fs::read_to_string(path).unwrap_or_else(|error| panic!("read {}: {error}", path.display()))
}
