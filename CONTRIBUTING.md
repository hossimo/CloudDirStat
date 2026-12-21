# Contributing to CloudDirStat

Thanks for your interest! Bug reports, test results from real Google Cloud and Azure buckets, and pull requests are all welcome. For anything bigger than a small fix, please [open an issue](https://github.com/hossimo/CloudDirStat/issues) first so we can talk it over.

## Ground rules

- **Never write to a bucket.** CloudDirStat only lists. It must never add, change, or delete data in any bucket or container, or read file contents. A feature that would need a write is out of scope, even as an opt-in.
- **Least privilege.** A scan needs only permission to list. When an optional permission is missing, the feature it enables is skipped with a warning; the scan doesn't fail. A new API call means updating the permission tables in the README and [`docs/iam-policy.json`](docs/iam-policy.json).
- **No secrets in logs, errors, or the repository.** Keys and tokens are never printed, logged, or saved. Error messages that mention a URL show only its host, because SAS tokens travel in the query string. There is no telemetry.
- **Made-up data only.** The repository is public: never commit real bucket, account, or object names. Use the [demo data](#demo-data-for-screenshots) for screenshots.

## Building from source

1. Install Rust with [rustup](https://rustup.rs). On Windows you also need the Visual Studio C++ Build Tools.
2. Build:

   ```sh
   cargo build --release --locked
   ```

   `--locked` uses exactly the dependency versions in `Cargo.lock`, the ones the releases are built with. `rust-toolchain.toml` picks the Rust version; rustup installs it the first time.

   The programs are `target/release/clouddirstat` and `target/release/clouddirstat-gui` (with `.exe` on Windows).

## Development commands

```sh
cargo run -p clouddirstat -- scan s3://my-bucket
cargo run -p clouddirstat-gui   # or the alias: cargo gui
cargo test --workspace --all-features
cargo clippy --workspace --all-targets -- -D warnings
cargo clippy --workspace --all-targets --all-features -- -D warnings
cargo fmt --all
```

CI runs `cargo fmt`, both clippy commands, and the tests on Linux, Windows, and macOS. Please run them before opening a pull request. Tests that talk to a real cloud are marked `#[ignore]` and only run when asked for.

## Project layout

| Crate | Purpose |
|---|---|
| `crates/core` | Folder tree, size and cost totals, filters, treemap layout. No network access. |
| `crates/providers` | Listing for S3 (with CloudWatch estimates), Google Cloud Storage, and Azure, plus price tables. |
| `crates/cli` | The `clouddirstat` command-line program. |
| `crates/gui` | The `clouddirstat-gui` app (egui). |

Scanners send objects in batches while they list, and the tree is built as they arrive, so the app can draw while a scan runs. Each object takes a 48-byte node plus its name, stored in fixed-size blocks; full object keys are never kept. That is about 66 bytes per object. Measure it with:

```sh
cargo run --release -p clouddirstat-core --features demo --example memory -- 10000000
```

The treemap is laid out again about once a second while a scan runs (less often if a layout gets slow, so it never takes more than about a tenth of the app's time). Layout only visits rectangles big enough to see, so its cost follows the window size more than the object count. Time it for a demo scan plus one flat folder of tiny objects with:

```sh
cargo run --release -p clouddirstat-core --features demo --example treemap -- 5000000 1000000
```

## Price tables

The built-in prices are generated from the providers' public price lists (no credentials needed). Refresh all three before a release:

```sh
python scripts/update_prices.py
```

It runs the three scripts below, keeps going if one fails, and ends with a summary: which failed (their old table stays as it was) and which have new prices rather than only a new date. It exits with status 1 if any failed. Review the result with `git diff crates/providers/src`, then commit it. Each script can also be run on its own:

```sh
python scripts/update_s3_prices.py
python scripts/update_gcs_prices.py
python scripts/update_azure_prices.py
```

## Demo data (for screenshots)

Build the app with the `demo` feature to scan made-up buckets instead of a real cloud, so screenshots never show real data. Release builds never include it.

```sh
cargo run --release -p clouddirstat-gui --features demo -- s3://
cargo demo s3://   # the same, via the alias in .cargo/config.toml
```

`s3://` shows six fictional `acme-*` buckets; `s3://acme-backups/` shows one. The data is the same every time; set `CLOUDDIRSTAT_DEMO_OBJECTS` for more or fewer objects (default 120,000).

## Version numbers

Versions come from git tags: after `git tag v0.2.0`, builds report `0.2.0`, and builds from later commits report `0.2.0+N` (N commits since the tag). Without a tag, the version in `Cargo.toml` is used. `--version` and the app's Help window also show the commit.

## Making a release

From an up-to-date `main`, run the release script with the kind of release: `patch` for fixes (1.2.4 → 1.2.5), `minor` for new features (→ 1.3.0), `major` for big or breaking changes (→ 2.0.0), or an exact `vX.Y.Z`:

```sh
scripts/release.sh patch --wait        # bash (Git Bash on Windows)
scripts/release.ps1 patch -Wait        # PowerShell
```

It refuses unless `main` is clean and the same as GitHub's, the new version is newer than the last tag, there are commits since it, and CI passed on that commit. Then it runs `cargo fmt --check` and the tests, shows the commits since the last release, and asks before pushing the tag. With `--wait` (`-Wait`) it watches the build, lists the files attached to the draft, checks both Windows installers are there, and asks whether to publish it (answer no to edit the notes on the Releases page first). `--dry-run` (`-DryRun`) does every check and the tests and changes nothing; `-y` (`-Yes`) skips the questions, and with `--wait` also publishes.

The script needs git, the GitHub CLI (`gh auth login`), and Rust. Without it, push the tag by hand:

```sh
git tag -a v0.2.0 -m v0.2.0
git push origin v0.2.0
```

The tag runs the **Release** workflow, which:

- checks that the tag is `vX.Y.Z` and on `main` (any other tag is refused), and runs the tests;

- builds all six targets (Windows, macOS, and Linux, each on x64 and ARM64);
- joins the two Mac builds into a universal `CloudDirStat.app` in a DMG (`scripts/macos_app.sh`, which also runs on any Mac) and a universal command line;
- builds a Windows installer for each Windows target (`scripts/windows_installer.iss`, [Inno Setup](https://jrsoftware.org/isinfo.php)), and checks it by installing, running, and uninstalling it;
- attaches everything to the tag's release, creating a **draft** with generated notes if there isn't one yet: two files for Mac, an installer and an archive per Windows target, and an archive per Linux target;
- records a build provenance attestation for every file (see [Checking a download](README.md#checking-a-download)).

When the workflow is done, open the draft on the Releases page, edit the notes, and publish it. The files are already attached, so nobody sees a release without downloads. To write the notes first, create a draft for the tag on GitHub before pushing it; the workflow adds the files to that draft. (GitHub runs no workflows when a draft is created, so the tag push is what starts the build.)

A tag push never replaces files already attached to a release. To rebuild them, run the workflow by hand from the Actions tab with that tag, which replaces them. With no tag it only builds, which is useful for testing. Actions are pinned to commit SHAs, which Dependabot keeps up to date.

### Winget

Publishing a full release (or turning a pre-release into one) runs the **Winget** workflow, which uses [Komac](https://github.com/russellbanks/Komac) to open a pull request at [microsoft/winget-pkgs](https://github.com/microsoft/winget-pkgs) adding the new version of `Downrighttech.CloudDirStat`. Drafts and pre-releases are skipped. Publish only after the Release workflow has attached the installers; if it hasn't, the Winget run stops with an error, and running it by hand from the Actions tab with the tag retries it. Its **dry run** option builds the manifests without opening a pull request.

It needs a `WINGET_TOKEN` repository secret: a classic GitHub token with the `public_repo` and `workflow` scopes, from the account whose winget-pkgs fork the pull requests come from. Komac creates a branch in that fork from Microsoft's latest commit, and GitHub refuses it ("does not have the correct permissions to execute `CreateRef`") without `workflow` whenever Microsoft has changed their workflow files since the fork was last synced. A dry run creates no branch, so it passes either way. Winget pins each installer's hash, so never replace a release's files after its winget pull request is open.

### The Windows installer

`scripts/windows_installer.iss` is the whole installer. To build one locally, install [Inno Setup 7](https://jrsoftware.org/isdl.php), build the release programs, and run its compiler from the repository root:

```powershell
cargo build --release --locked
& "C:\Program Files\Inno Setup 7\ISCC.exe" /DVersion=1.2.3 /DArch=x64 scripts\windows_installer.iss
```

The installer lands in `dist\`. Run it with `/CURRENTUSER` or `/ALLUSERS` to skip the question, and `/VERYSILENT` to show nothing. The workflow pins the Inno Setup download (`INNO_URL` and `INNO_SHA256` in `release.yml`); to update it, download the new version, check its signature (Pyrsys B.V.), and replace both. Never change `AppId` in the script: Windows and winget use it to find the installed copy to upgrade or remove.

## License

By contributing, you agree that your contributions are dual-licensed under [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE), like the rest of the project.
