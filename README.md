# setup-nsh

A fast, zero-dependency GitHub Action to install the [Native Shell (`nsh`)](https://github.com/longbridge/nsh) CLI and runtime components on Linux, macOS, and Windows.

Designed for concise usage and maximum CI speed:
- **Zero runtime overhead**: pure composite action — no Node bootstrap, no `brew install`, no Docker startup.
- **Fast version resolution**: exact versions (`v0.9.0`, `0.9.0`) require **zero** network calls to resolve; `stable` uses a single `HEAD` redirect and `nightly` reads `nsh-release.json` (no GitHub API rate limits).
- **Two-tier caching**: checks `$RUNNER_TOOL_CACHE` locally first (instant hit on self-hosted runners and repeated steps), then restores/saves via `actions/cache@v6` (including partial restore-key hits when adding components).
- **Fast download & extraction on cache miss**: concurrent archive + `.sha256` verification, multi-core `pigz` extraction when available on Unix, and native `curl.exe` + `tar.exe` on Windows (10–20× faster than PowerShell `Expand-Archive`).

## Usage

### Stable (default)

```yaml
steps:
  - uses: actions/checkout@v7
  - uses: native-shell/setup-nsh@v1
  - run: nsh check
  - run: nsh test
```

### Nightly

```yaml
steps:
  - uses: actions/checkout@v7
  - uses: native-shell/setup-nsh@v1
    with:
      version: nightly
  - run: nsh --version
```

> [!TIP]
> If a `nightly` ref/tag is maintained in this repository, `- uses: native-shell/setup-nsh@nightly` also defaults to the `nightly` channel (similar to `dtolnay/rust-toolchain@nightly`).

### Specific or partial version

```yaml
steps:
  - uses: actions/checkout@v7
  - uses: native-shell/setup-nsh@v1
    with:
      version: v0.9.0 # also accepts `0.9.0` or partial versions like `0.8`
```

### With runtime components

Install additional target runtimes (`android`, `android-symbols`, `ios`, `web`, `gpui`, `tui`, `macos-linker`, `linux-linker`, `windows-linker`) ahead of time and cache them together with `nsh`:

```yaml
steps:
  - uses: actions/checkout@v7
  - uses: native-shell/setup-nsh@v1
    with:
      version: stable
      components: android, web
```

### Matrix testing across channels and versions

```yaml
jobs:
  test:
    runs-on: ${{ matrix.os }}
    strategy:
      matrix:
        os: [ubuntu-latest, macos-latest, windows-latest]
        nsh: [stable, nightly, "0.8"]
    steps:
      - uses: actions/checkout@v7
      - uses: native-shell/setup-nsh@v1
        with:
          version: ${{ matrix.nsh }}
      - run: nsh test
```

### Windows installers

`nsh package --target windows` makes `<app>-setup.exe` when it finds a compiler of Inno Setup scripts. On Windows
runners this action installs one, [NSH Setup](https://github.com/huacnlee/nsh-setup), and puts its `ISCC` before an Inno
Setup in `PATH`. To stay with that Inno Setup, turn it off:

```yaml
steps:
  - uses: native-shell/setup-nsh@v1
    with:
      nsh-setup: false
```

On Linux (`x86_64`) and macOS (`arm64`), `nsh-setup: latest` installs it.

## Inputs

All inputs are optional.

| Name | Description | Default |
| --- | --- | --- |
| `version` | NSH version or channel to install: `stable` (latest release), `nightly` (latest nightly build of `main`), a partial version (`0.8`, `v0.8`), or an exact release (`v0.9.0`, `0.9.0`). | `stable` |
| `components` | Comma- or whitespace-separated list of NSH components to install via `nsh component add` (e.g., `android, web`). | `""` |
| `cache` | Cache the installed NSH distribution and components across workflow runs using `actions/cache`. | `true` |
| `nsh-setup` | [NSH Setup](https://github.com/huacnlee/nsh-setup) to install: `latest`, an exact version (`0.1.1`), or `false`. `auto` is the latest on Windows runners and none on others. | `auto` |
| `token` | GitHub token used only when resolving partial versions (e.g., `0.8`) via the GitHub API. | `${{ github.token }}` |

## Outputs

| Name | Description | Example |
| --- | --- | --- |
| `version` | Installed NSH version number. | `0.9.0` |
| `nsh-version` | Full output of `nsh --version`. | `nsh 0.9.0 (24aaed6)` |
| `tag` | Resolved GitHub release tag. | `v0.9.0`, `nightly` |
| `channel` | Resolved release channel (`stable` or `nightly`). | `stable`, `nightly` |
| `cachekey` | Short build identifier suitable for custom cache keys. | `v0.9.0`, `nightly-20261210-79cdf20` |
| `nsh-setup-version` | Installed version of NSH Setup, empty without it. | `0.1.1` |
| `cache-hit` | Whether NSH was restored from local tool cache or GitHub Actions cache (`true` / `false`). | `true` |

## Supported platforms

| OS | Architectures |
| --- | --- |
| Linux | `x86_64`, `arm64` |
| macOS | `arm64` (Apple silicon), `x86_64` |
| Windows | `x86_64`, `arm64` |

## License

Apache-2.0
