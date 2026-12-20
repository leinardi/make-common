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

//! Scratch git repositories for the tests that drive a repository script: files, commits and tags
//! in a temporary directory, with every git command and script run under [`gitenv::isolate`], so
//! under the commit hook nothing reaches the repository being committed.

use std::fs;
use std::io::ErrorKind;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};
use std::thread;
use std::time::Duration;

use crate::gitenv;

/// A temporary git repository, removed when dropped.
#[derive(Debug)]
pub struct Scratch {
    directory: tempfile::TempDir,
}

/// What a script printed and how it exited.
#[derive(Debug)]
pub struct Run {
    /// Whether it exited with status 0.
    pub success: bool,
    /// Its standard output and standard error, in that order.
    pub text: String,
}

impl Scratch {
    /// An empty repository on branch `main`, with a committer identity of its own.
    ///
    /// # Panics
    ///
    /// The directory cannot be made, or git fails.
    #[must_use]
    pub fn new() -> Self {
        let directory =
            tempfile::tempdir().unwrap_or_else(|error| panic!("scratch directory: {error}"));
        let scratch = Self { directory };
        scratch.git(&["init", "--quiet", "--initial-branch=main"]);
        scratch.git(&["config", "user.name", "Scratch"]);
        scratch.git(&["config", "user.email", "scratch@example.com"]);
        scratch.git(&["config", "commit.gpgsign", "false"]);
        scratch.git(&["config", "tag.gpgsign", "false"]);
        scratch
    }

    /// The repository's directory.
    #[must_use]
    pub fn path(&self) -> &Path {
        self.directory.path()
    }

    /// The absolute path of a slash-separated path inside the repository.
    #[must_use]
    pub fn join(&self, relative: &str) -> PathBuf {
        self.path().join(relative)
    }

    /// Writes `content` to `relative`, creating its directory.
    ///
    /// # Panics
    ///
    /// The file cannot be written.
    pub fn write(&self, relative: &str, content: &str) {
        let path = self.join(relative);
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent)
                .unwrap_or_else(|error| panic!("create the directory of {relative}: {error}"));
        }
        fs::write(&path, content).unwrap_or_else(|error| panic!("write {relative}: {error}"));
    }

    /// Reads `relative`.
    ///
    /// # Panics
    ///
    /// The file cannot be read.
    #[must_use]
    pub fn read(&self, relative: &str) -> String {
        fs::read_to_string(self.join(relative))
            .unwrap_or_else(|error| panic!("read {relative}: {error}"))
    }

    /// Writes the script `content` to `relative`, executable.
    ///
    /// # Panics
    ///
    /// It cannot be written.
    pub fn write_script(&self, relative: &str, content: &str) {
        self.write(relative, content);
        fs::set_permissions(self.join(relative), fs::Permissions::from_mode(0o755))
            .unwrap_or_else(|error| panic!("make {relative} executable: {error}"));
    }

    /// Runs git with `args`.
    ///
    /// # Panics
    ///
    /// git cannot run or fails, with its standard error.
    pub fn git(&self, args: &[&str]) {
        let _stdout = self.git_stdout(args);
    }

    /// Runs git with `args` and returns its trimmed standard output.
    ///
    /// # Panics
    ///
    /// git cannot run or fails, with its standard error.
    #[must_use]
    pub fn git_stdout(&self, args: &[&str]) -> String {
        let output = gitenv::isolate(Command::new("git").args(args).current_dir(self.path()))
            .output()
            .unwrap_or_else(|error| panic!("run git {args:?}: {error}"));
        assert!(
            output.status.success(),
            "git {args:?}: {}",
            String::from_utf8_lossy(&output.stderr)
        );
        String::from_utf8_lossy(&output.stdout).trim().to_owned()
    }

    /// Stages everything and commits it (an empty commit when nothing changed).
    pub fn commit(&self, message: &str) {
        self.git(&["add", "--all"]);
        self.git(&[
            "commit",
            "--quiet",
            "--allow-empty",
            "--no-verify",
            "-m",
            message,
        ]);
    }

    /// Tags the current commit.
    pub fn tag(&self, name: &str) {
        self.git(&["tag", name]);
    }

    /// `git status --porcelain`: empty when the tree is clean.
    #[must_use]
    pub fn status(&self) -> String {
        self.git_stdout(&["status", "--porcelain"])
    }

    /// Runs the script at `relative` with `args` and the extra `env`, from the repository root.
    ///
    /// # Panics
    ///
    /// The script cannot be started.
    #[must_use]
    pub fn run(&self, relative: &str, args: &[&str], env: &[(&str, &str)]) -> Run {
        let mut command = Command::new(self.join(relative));
        command.args(args).current_dir(self.path());
        for (name, value) in env {
            command.env(name, value);
        }
        // A script written just now can still be open for writing in a child that another test
        // thread forked meanwhile (it inherits the descriptor until its exec), and the kernel
        // refuses to run a file open for writing: retried until that child has exec'd.
        let mut attempts = 0;
        let output: Output = loop {
            match gitenv::isolate(&mut command).output() {
                Err(error) if error.kind() == ErrorKind::ExecutableFileBusy && attempts < 100 => {
                    attempts += 1;
                    thread::sleep(Duration::from_millis(10));
                }
                result => break result.unwrap_or_else(|error| panic!("run {relative}: {error}")),
            }
        };
        Run {
            success: output.status.success(),
            text: format!(
                "{}{}",
                String::from_utf8_lossy(&output.stdout),
                String::from_utf8_lossy(&output.stderr)
            ),
        }
    }
}

impl Default for Scratch {
    fn default() -> Self {
        Self::new()
    }
}
