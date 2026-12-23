# DotBGE File Encryption — GitHub Action

[![CI](https://github.com/dotbge/bge-encrypt-action/actions/workflows/ci.yml/badge.svg)](https://github.com/dotbge/bge-encrypt-action/actions/workflows/ci.yml)

**Encrypt CI build artifacts with a public `.bgekey` — zero private keys and zero passphrases in GitHub Secrets.**

This Composite Action downloads the official prebuilt [`bge` CLI](https://github.com/dotbge/bge-cli) binary, verifies its SHA-256 digest, encrypts your files or folders in the open [**BGE v3 `.bge` format**](https://github.com/dotbge/bge-format) (`RSA-4096-OAEP + AES-256-GCM`), and verifies the container framing and recipient Key ID before you upload the artifact.

Decrypt the downloaded `.bge` artifact locally on **macOS** (RAM-only preview in [DotBGE for macOS](https://dotbge.app/macos) behind Touch ID), **iPhone / iPad**, **Android**, or the **`bge` CLI** on macOS and Linux.

---

## Why public-key CI artifact encryption?

- **Zero private keys or passphrases in CI:** Commit the recipient's **public** `.bgekey` identity card in your repo (or store it in a GitHub Repository Variable). Even someone with read access to workflow logs or artifact storage cannot decrypt the uploaded `.bge` file.
- **Pinned Key ID verification:** Pass `recipient-id` to abort before encrypting if the key file ever changes, then verify the written `.bge` container with `bge encrypt --verify` and `bge verify --expect-recipient-id` before upload.
- **Supply-chain verified CLI install:** Verifies the downloaded `bge` release against pinned SHA-256 digests (`v0.2.1`) or official `SHA256SUMS` across **Linux `x86_64`**, **Linux `aarch64`**, and **macOS Universal** runners.
- **Hide internal filenames:** Set `archive: 'true'` to bundle a folder or multiple files into one `.bge` container so individual filenames never appear in CI artifact listings.
- **Private-key guardrail:** Refuses any `recipient-key` file or inline value containing a `PRIVATE KEY` header.

---

## Quick Start

### 1. Commit a public `.bgekey` identity card

Export your public `.bgekey` card from **DotBGE** (macOS / iPhone / iPad / Android) or generate one with `bge keygen` + `bge card`, then commit it to your repository (e.g. `.github/keys/release-owner.bgekey`). A `.bgekey` contains **only** a public key, display name, and 16-hex Key ID — safe even in public repositories.

### 2. Seal & upload the artifact in GitHub Actions

```yaml
name: Build and seal release artifact

on:
  workflow_dispatch:

jobs:
  seal:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - name: Build release output
        run: |
          mkdir -p dist
          echo "Build artifact $(date -u +%FT%TZ)" > dist/release-notes.txt

      - name: Encrypt dist/ for release owner (public key only)
        id: seal
        uses: dotbge/bge-encrypt-action@v1
        with:
          input: dist/
          archive: 'true'
          output: release-artifact.bge
          recipient-key: .github/keys/release-owner.bgekey
          recipient-id: A1B2C3D4E5F6A7B8   # Replace with your 16-hex Key ID

      - name: Upload encrypted artifact
        uses: actions/upload-artifact@v4
        with:
          name: release-artifact
          path: ${{ steps.seal.outputs.output-path }}
```

### 3. Decrypt locally

- **DotBGE app (macOS / iOS / Android):** Download `release-artifact.bge` and open it directly in DotBGE (RAM-only preview behind Touch ID / Face ID / StrongBox).
- **CLI (macOS / Linux):**
  ```bash
  bge decrypt release-artifact.bge -k release-owner.pem -x
  ```

---

## More Usage Examples

### Inline public `.bgekey` from a GitHub Repository Variable

```yaml
- uses: dotbge/bge-encrypt-action@v1
  with:
    input: dist/report.pdf
    output: dist/report.pdf.bge
    recipient-key: ${{ vars.RELEASE_OWNER_BGEKEY }}
    recipient-id: ${{ vars.RELEASE_OWNER_KEY_ID }}
```

### Encrypt multiple paths into one `.bge` archive

```yaml
- uses: dotbge/bge-encrypt-action@v1
  with:
    input: |
      dist/app.tar.gz
      dist/SHA256SUMS
    archive: 'true'
    output: release-bundle.bge
    recipient-key: .github/keys/release-owner.bgekey
    recipient-id: A1B2C3D4E5F6A7B8
```

### Password mode (when recipient does not have a `.bgekey`)

Passphrases are delivered strictly via the `BGE_PASSPHRASE` environment variable (`--password-env`), never as command-line arguments.

```yaml
- uses: dotbge/bge-encrypt-action@v1
  with:
    input: dist/export.csv
    output: dist/export.csv.bge
    password: ${{ secrets.ARTIFACT_PASSPHRASE }}
```

### Install `bge` only (`setup-bge` mode)

```yaml
- uses: dotbge/bge-encrypt-action@v1
  with:
    install-only: 'true'

- run: bge capabilities --json
```

---

## Inputs

| Input | Required | Default | Description |
|---|---|---|---|
| `input` | Unless `install-only` | `''` | File, folder, or newline-separated list of paths to encrypt (multiple paths require `archive: 'true'`). |
| `output` | No | `''` | Explicit output `.bge` file or directory path. Defaults to `<input>.bge`, `<folder>.zip.bge` (`archive: 'true'`), or `<folder>_bge/`. |
| `recipient-key` | Mode-dependent | `''` | Public `.bgekey` card or RSA-4096 `.pub.pem` — either a repo file path or inline public key text. Mutually exclusive with `password`. |
| `recipient-id` | Recommended | `''` | Expected 16-hex recipient Key ID. Fails before encrypting if the imported key's Key ID does not match. |
| `password` | Mode-dependent | `''` | Passphrase from `${{ secrets.* }}` for password mode. Mutually exclusive with `recipient-key`. |
| `archive` | No | `'false'` | Bundle a folder or multiple inputs into a single `.bge` archive (hides internal filenames). |
| `force` | No | `'false'` | Overwrite an existing output path (`--force`). |
| `verify` | No | `'true'` | Verify framing, exact byte length, and pinned Key ID (`--verify` + standalone `bge verify` for single-file/archive RSA outputs). |
| `version` | No | `'0.2.1'` | `bge` CLI version to install from `dotbge/bge-cli` Releases (`>= 0.2.0`). |
| `sha256` | No | `''` | Optional expected 64-hex SHA-256 digest of the downloaded `bge` archive (overrides built-in `0.2.1` pins / `SHA256SUMS`). |
| `install-only` | No | `'false'` | Download, verify, and add `bge` to `PATH` without running `bge encrypt`. |

## Outputs

| Output | Description |
|---|---|
| `bge-version` | Installed `bge` CLI version (e.g. `0.2.1`). |
| `output-path` | Path to the generated `.bge` file or encrypted directory. |
| `key-id` | Uppercase 16-hex recipient Key ID used (RSA mode only). |
| `verified` | `'true'` or `'false'` indicating post-encryption verification status. |
| `sha256` | Lowercase SHA-256 hex digest of the generated `.bge` file (single file / archive outputs). |
| `result-json` | Compact JSON envelope emitted by `bge encrypt --json` (`schemaVersion: 1`). |

---

## Supported Runners

| Runner | Binary Verified |
|---|---|
| `ubuntu-latest` (Linux `x86_64`) | `bge-<ver>-linux-x86_64.tar.gz` (static binary) |
| `ubuntu-24.04-arm` (Linux `aarch64`) | `bge-<ver>-linux-aarch64.tar.gz` (static binary) |
| `macos-latest` (Apple Silicon & Intel) | `bge-<ver>-macos-universal.zip` (Developer ID signed & Apple notarized) |

---

## Open Format vs. Free Closed-Source CLI

- **This Action (`action.yml`, `scripts/`, docs):** Open-source under the **MIT License** (see [`LICENSE`](LICENSE)).
- **`.bge` v3 Format Spec & Test Vectors:** Open under **CC BY 4.0** at [`dotbge/bge-format`](https://github.com/dotbge/bge-format).
- **`bge` CLI Prebuilt Binaries:** Free closed-source proprietary freeware for personal, commercial, and CI/CD use — distributed with `SHA256SUMS` at [`dotbge/bge-cli`](https://github.com/dotbge/bge-cli).

See [`SECURITY.md`](SECURITY.md) and [dotbge.app/security](https://dotbge.app/security) for the full trust boundary and security disclosure policy.
