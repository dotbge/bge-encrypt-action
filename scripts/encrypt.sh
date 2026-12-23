#!/usr/bin/env bash
#
# encrypt.sh — Validate inputs, import public key (file or inline) into an
# isolated ephemeral BGE_HOME, enforce pinned recipient Key ID matching, run
# `bge encrypt --verify --json`, run standalone `bge verify` for single-file /
# archive RSA outputs, and write safe outputs to GITHUB_OUTPUT.
#
# Compatible with bash 3.2+ (macOS) and bash 5+ (Linux).
#
set -euo pipefail

die() {
  printf '::error::%s\n' "$*" >&2
  exit 1
}

normalize_bool() {
  local name="$1"
  local raw
  raw="$(printf '%s' "$2" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')"
  case "$raw" in
    true)  printf 'true' ;;
    false) printf 'false' ;;
    *)     die "Invalid boolean value for '${name}': expected 'true' or 'false', got '${2}'." ;;
  esac
}

sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print tolower($1)}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print tolower($1)}'
  else
    python3 - "$1" <<'PY'
import hashlib, sys
h = hashlib.sha256()
with open(sys.argv[1], "rb") as f:
    for chunk in iter(lambda: f.read(1024 * 1024), b""):
        h.update(chunk)
print(h.hexdigest())
PY
  fi
}

INSTALL_ONLY="$(normalize_bool "install-only" "${INPUT_INSTALL_ONLY:-false}")"
ARCHIVE="$(normalize_bool "archive" "${INPUT_ARCHIVE:-false}")"
FORCE="$(normalize_bool "force" "${INPUT_FORCE:-false}")"
VERIFY="$(normalize_bool "verify" "${INPUT_VERIFY:-true}")"

if [ "$INSTALL_ONLY" = "true" ]; then
  echo "install-only is true — bge is installed and on PATH; skipping encryption."
  exit 0
fi

BGE_BIN="${BGE_BIN:-bge}"
[ -x "$BGE_BIN" ] || command -v "$BGE_BIN" >/dev/null 2>&1 || die "bge executable not found at '${BGE_BIN}'."

# Defensively mask password if supplied
PASSWORD="${INPUT_PASSWORD:-}"
if [ -n "$PASSWORD" ]; then
  while IFS= read -r pw_line || [ -n "$pw_line" ]; do
    [ -n "$pw_line" ] && printf '::add-mask::%s\n' "$pw_line"
  done <<< "$PASSWORD"
fi

# Parse newline-separated input paths (bash 3.2 safe)
INPUT_PATHS=()
while IFS= read -r raw_line || [ -n "$raw_line" ]; do
  trimmed="$(printf '%s' "$raw_line" | tr -d '\r' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
  [ -z "$trimmed" ] && continue
  if [ "$trimmed" = "-" ]; then
    die "Stdin ('-') is not supported in the 'input' parameter; provide file or directory paths."
  fi
  if [ ! -e "$trimmed" ]; then
    die "Input path does not exist: ${trimmed}"
  fi
  INPUT_PATHS+=("$trimmed")
done <<< "${INPUT_INPUT:-}"

if [ "${#INPUT_PATHS[@]}" -eq 0 ]; then
  die "'input' is required unless 'install-only' is 'true'."
fi

if [ "${#INPUT_PATHS[@]}" -gt 1 ] && [ "$ARCHIVE" != "true" ]; then
  die "Multiple input paths (${#INPUT_PATHS[@]}) require 'archive: true'."
fi

RECIPIENT_KEY_RAW="${INPUT_RECIPIENT_KEY:-}"
RECIPIENT_KEY_TRIMMED="$(printf '%s' "$RECIPIENT_KEY_RAW" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
RECIPIENT_ID_RAW="$(printf '%s' "${INPUT_RECIPIENT_ID:-}" | tr -d '[:space:]')"
OUTPUT_PATH_ARG="$(printf '%s' "${INPUT_OUTPUT:-}" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"

HAS_RECIPIENT_KEY="false"
[ -n "$RECIPIENT_KEY_TRIMMED" ] && HAS_RECIPIENT_KEY="true"
HAS_PASSWORD="false"
[ -n "$PASSWORD" ] && HAS_PASSWORD="true"

if [ "$HAS_RECIPIENT_KEY" = "true" ] && [ "$HAS_PASSWORD" = "true" ]; then
  die "Specify either 'recipient-key' or 'password', not both."
fi
if [ "$HAS_RECIPIENT_KEY" = "false" ] && [ "$HAS_PASSWORD" = "false" ]; then
  die "Specify 'recipient-key' (recommended public .bgekey / .pub.pem) or 'password'."
fi
if [ "$HAS_PASSWORD" = "true" ] && [ -n "$RECIPIENT_ID_RAW" ]; then
  die "'recipient-id' can only be used with 'recipient-key', not with 'password'."
fi

# Isolated ephemeral workspace & BGE_HOME (never reads or mutates runner ~/.bge)
TMP_WORK="$(mktemp -d)"
chmod 700 "$TMP_WORK"
trap 'rm -rf "${TMP_WORK:-}"' EXIT
export BGE_HOME="${TMP_WORK}/bge-home"

CMD=("$BGE_BIN" encrypt)
ADDED_KEY_ID=""
MODE=""

if [ "$HAS_RECIPIENT_KEY" = "true" ]; then
  MODE="rsa"
  KEY_FILE=""

  # Guard against accidentally pasting or pointing to a private key
  if printf '%s' "$RECIPIENT_KEY_RAW" | grep -q 'PRIVATE KEY'; then
    die "Refusing to accept a private key in 'recipient-key'. Provide ONLY a public .bgekey card or RSA-4096 .pub.pem public key."
  fi

  # Detect inline .bgekey JSON or inline PEM vs repository file path
  FIRST_CHAR="$(printf '%s' "$RECIPIENT_KEY_TRIMMED" | cut -c1)"
  if [ "$FIRST_CHAR" = "{" ]; then
    KEY_FILE="${TMP_WORK}/recipient.bgekey"
    printf '%s\n' "$RECIPIENT_KEY_TRIMMED" > "$KEY_FILE"
    chmod 600 "$KEY_FILE"
  elif printf '%s' "$RECIPIENT_KEY_RAW" | grep -q -- '-----BEGIN '; then
    KEY_FILE="${TMP_WORK}/recipient.pub.pem"
    printf '%s\n' "$RECIPIENT_KEY_TRIMMED" > "$KEY_FILE"
    chmod 600 "$KEY_FILE"
  else
    KEY_FILE="$RECIPIENT_KEY_TRIMMED"
    if [ ! -f "$KEY_FILE" ]; then
      die "Public key file not found: ${KEY_FILE}"
    fi
    if grep -q 'PRIVATE KEY' "$KEY_FILE"; then
      die "Refusing to import '${KEY_FILE}': file appears to contain a PRIVATE KEY. Only public .bgekey or .pub.pem keys are allowed."
    fi
  fi

  ADD_OUT="$("$BGE_BIN" contact add "$KEY_FILE" -n "ci-recipient" --json)" \
    || die "Failed to import recipient public key. Ensure it is a valid .bgekey card or RSA-4096 PEM public key."

  ADDED_KEY_ID="$(python3 - "$ADD_OUT" <<'PY'
import json, re, sys
data = json.loads(sys.argv[1])
if not data.get("ok"):
    sys.exit(1)
kid = str(data.get("result", {}).get("keyId", "")).strip().upper()
if not re.fullmatch(r"[0-9A-F]{16}", kid):
    sys.exit(1)
print(kid)
PY
)" || die "Failed to parse 16-hex keyId from 'bge contact add --json'."

  if [ -n "$RECIPIENT_ID_RAW" ]; then
    EXPECTED_KEY_ID="$(printf '%s' "$RECIPIENT_ID_RAW" | tr '[:lower:]' '[:upper:]')"
    if ! printf '%s' "$EXPECTED_KEY_ID" | grep -Eq '^[0-9A-F]{16}$'; then
      die "Invalid 'recipient-id': expected 16 hexadecimal characters, got '${RECIPIENT_ID_RAW}'."
    fi
    if [ "$ADDED_KEY_ID" != "$EXPECTED_KEY_ID" ]; then
      die "Recipient Key ID mismatch: imported public key has Key ID ${ADDED_KEY_ID}, but 'recipient-id' expected ${EXPECTED_KEY_ID}."
    fi
  fi

  echo "Imported recipient public key (Key ID: ${ADDED_KEY_ID})"
  CMD+=(--recipient-id "$ADDED_KEY_ID")
else
  MODE="password"
  export BGE_PASSPHRASE="$PASSWORD"
  CMD+=(--password-env BGE_PASSPHRASE)
fi

[ "$ARCHIVE" = "true" ] && CMD+=(-a)
[ -n "$OUTPUT_PATH_ARG" ] && CMD+=(-o "$OUTPUT_PATH_ARG")
[ "$FORCE" = "true" ] && CMD+=(-f)
[ "$VERIFY" = "true" ] && CMD+=(--verify)
CMD+=(--json --)
CMD+=("${INPUT_PATHS[@]}")

set +e
ENC_JSON="$("${CMD[@]}")"
ENC_EXIT=$?
set -e

# Clear passphrase from environment immediately after encryption
unset BGE_PASSPHRASE || true

if [ "$ENC_EXIT" -ne 0 ]; then
  if [ -n "$ENC_JSON" ]; then
    printf '%s\n' "$ENC_JSON" >&2
  fi
  die "bge encrypt failed with exit code ${ENC_EXIT}."
fi

# Validate JSON envelope and extract outputs cleanly
PARSED_FILE="${TMP_WORK}/parsed.env"
python3 - "$ENC_JSON" "$MODE" "$ADDED_KEY_ID" "$VERIFY" "$PARSED_FILE" <<'PY'
import json, sys

raw_json, mode, expected_kid, expect_verify, out_env = sys.argv[1:6]
data = json.loads(raw_json)
if not data.get("ok"):
    raise SystemExit(f"bge encrypt returned ok=false: {data.get('error')} — {data.get('message')}")

res = data.get("result") or {}
kind = str(res.get("kind", ""))
out_path = str(res.get("output", ""))
if not out_path:
    raise SystemExit("bge encrypt result missing 'output'")

actual_kid = str(res.get("keyId", "")).strip().upper()
if mode == "rsa":
    if actual_kid != expected_kid:
        raise SystemExit(f"Encrypted Key ID mismatch: expected {expected_kid}, got {actual_kid}")

verified = bool(res.get("verified", False))
if expect_verify == "true":
    if not verified:
        raise SystemExit("Verification was requested but result.verified is not true")
    if kind == "folder":
        failed = int(res.get("failedCount", 0))
        enc_count = int(res.get("encryptedCount", 0))
        ver_count = int(res.get("verifiedCount", 0))
        if failed != 0 or ver_count != enc_count:
            raise SystemExit(f"Folder encryption/verification incomplete: encrypted={enc_count}, verified={ver_count}, failed={failed}")

compact = json.dumps(data, separators=(",", ":"), sort_keys=True)

with open(out_env, "w", encoding="utf-8") as f:
    f.write(f"{kind}\n{out_path}\n{actual_kid}\n{'true' if verified else 'false'}\n{compact}\n")
PY

OUT_KIND="$(sed -n '1p' "$PARSED_FILE")"
OUT_PATH="$(sed -n '2p' "$PARSED_FILE")"
OUT_KEY_ID="$(sed -n '3p' "$PARSED_FILE")"
OUT_VERIFIED="$(sed -n '4p' "$PARSED_FILE")"
COMPACT_JSON="$(sed -n '5p' "$PARSED_FILE")"

# Extra standalone keyless verification check for single file / archive RSA outputs
if [ "$VERIFY" = "true" ] && [ "$MODE" = "rsa" ] && { [ "$OUT_KIND" = "file" ] || [ "$OUT_KIND" = "archive" ]; }; then
  VERIFY_JSON="$("$BGE_BIN" verify "$OUT_PATH" --expect-recipient-id "$ADDED_KEY_ID" --json)" \
    || die "Standalone 'bge verify' failed for ${OUT_PATH}."

  python3 - "$VERIFY_JSON" "$ADDED_KEY_ID" <<'PY' || die "Standalone 'bge verify' check did not pass."
import json, sys
data = json.loads(sys.argv[1])
expected_kid = sys.argv[2].upper()
res = data.get("result") or {}
if not data.get("ok") or not res.get("verified") or not res.get("recipientMatched"):
    sys.exit(1)
if str(res.get("keyId", "")).upper() != expected_kid:
    sys.exit(1)
PY
fi

OUT_SHA256=""
if [ -f "$OUT_PATH" ]; then
  OUT_SHA256="$(sha256_file "$OUT_PATH")"
fi

echo "Encrypted (${MODE}, kind=${OUT_KIND}) -> ${OUT_PATH}"
[ -n "$OUT_KEY_ID" ] && echo "Recipient Key ID: ${OUT_KEY_ID}"
echo "Verified: ${OUT_VERIFIED}"
[ -n "$OUT_SHA256" ] && echo "Output SHA-256: ${OUT_SHA256}"

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  python3 - "$GITHUB_OUTPUT" "$OUT_PATH" "$OUT_KEY_ID" "$OUT_VERIFIED" "$OUT_SHA256" "$COMPACT_JSON" <<'PY'
import secrets, sys
out_file, out_path, key_id, verified, digest, compact_json = sys.argv[1:7]
def write_out(f, key, val):
    delim = f"__BGE_OUT_{secrets.token_hex(12)}__"
    f.write(f"{key}<<{delim}\n{val}\n{delim}\n")
with open(out_file, "a", encoding="utf-8") as f:
    write_out(f, "output-path", out_path)
    write_out(f, "key-id", key_id)
    write_out(f, "verified", verified)
    write_out(f, "sha256", digest)
    write_out(f, "result-json", compact_json)
PY
fi

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "### DotBGE Artifact Encryption"
    echo ""
    echo "| Field | Value |"
    echo "|---|---|"
    printf '| Mode | `%s` (%s) |\n' "$MODE" "$OUT_KIND"
    printf '| Output | `%s` |\n' "$OUT_PATH"
    [ -n "$OUT_KEY_ID" ] && printf '| Recipient Key ID | `%s` |\n' "$OUT_KEY_ID"
    printf '| Verified | `%s` |\n' "$OUT_VERIFIED"
    [ -n "$OUT_SHA256" ] && printf '| Output SHA-256 | `%s` |\n' "$OUT_SHA256"
    echo ""
  } >> "$GITHUB_STEP_SUMMARY"
fi
