# Security Policy

## Reporting a Vulnerability

If you discover a security vulnerability in `dotbge/bge-encrypt-action`, the `bge` CLI, or the `.bge` v3 format, please report it privately rather than opening a public issue:

- **GitHub Private Vulnerability Reporting:** Use the **Security → Advisories → Report a vulnerability** button on this repository or [`dotbge/bge-cli`](https://github.com/dotbge/bge-cli/security/advisories).
- **Email:** `security@dotbge.app`

We acknowledge security reports within 72 hours and coordinate fixes before public disclosure.

---

## Action Security Model

1. **Zero expression injection:** All Action inputs are passed to bash scripts strictly via `env:` bindings — never interpolated directly inside `run:` shell commands.
2. **Public-key-first CI:** Recommended workflows commit only a public `.bgekey` identity card (or store it in a Repository Variable) and pin `recipient-id`. Private keys never touch CI runners.
3. **Private-key guardrail:** `scripts/encrypt.sh` rejects any `recipient-key` file or inline text containing a `PRIVATE KEY` header.
4. **No secret passphrases in `argv`:** When `password` mode is used, the passphrase is masked defensively with `::add-mask::`, exported only as `BGE_PASSPHRASE` (`--password-env`), and unset immediately after `bge encrypt` completes.
5. **SHA-256 verified downloads:** The default `bge` v0.2.1 archive checksums are pinned directly in `scripts/install-bge.sh`; custom versions verify against the official `SHA256SUMS` from `dotbge/bge-cli` Releases (or an explicit `sha256` input override).
6. **Isolated `BGE_HOME`:** Every run imports public keys into an ephemeral `0700` temporary `BGE_HOME` cleaned up on exit (`trap`), never modifying `~/.bge` on self-hosted runners.

For the full DotBGE trust boundary and cryptographic design, see [`dotbge/bge-cli/docs/TRUST_BOUNDARY.md`](https://github.com/dotbge/bge-cli/blob/main/docs/TRUST_BOUNDARY.md) and [dotbge.app/security](https://dotbge.app/security).
