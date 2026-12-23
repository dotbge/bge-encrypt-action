#!/usr/bin/env bash
#
# install-bge.sh — Download the official prebuilt `bge` CLI release for the
# current runner (Linux x86_64/aarch64 or macOS Universal), verify its SHA-256
# checksum, validate `bge capabilities --json`, and add it to GITHUB_PATH.
#
# Compatible with bash 3.2+ (macOS) and bash 5+ (Linux).
#
set -euo pipefail

die() {
  printf '::error::%s\n' "$*" >&2
  exit 1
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

VERSION="$(printf '%s' "${INPUT_VERSION:-0.2.1}" | tr -d '[:space:]')"
VERSION="${VERSION#[vV]}"
CUSTOM_SHA256="$(printf '%s' "${INPUT_SHA256:-}" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')"

# Validate semver format and >= 0.2.0
python3 - "$VERSION" <<'PY' || die "Invalid bge version '${VERSION}'. Expected semver >= 0.2.0 (e.g. 0.2.1)."
import re, sys
v = sys.argv[1]
m = re.fullmatch(r"([0-9]+)\.([0-9]+)\.([0-9]+)(?:[.-][0-9A-Za-z.-]+)?", v)
if not m:
    sys.exit(1)
parts = tuple(int(x) for x in m.groups())
if parts < (0, 2, 0):
    sys.exit(1)
PY

if [ -n "$CUSTOM_SHA256" ]; then
  if ! printf '%s' "$CUSTOM_SHA256" | grep -Eq '^[0-9a-f]{64}$'; then
    die "Invalid 'sha256' input: expected 64 hexadecimal characters."
  fi
fi

OS="$(uname -s)"
ARCH="$(uname -m)"

case "${OS}:${ARCH}" in
  Linux:x86_64|Linux:amd64)
    ASSET="bge-${VERSION}-linux-x86_64.tar.gz"
    ARCHIVE_TYPE="tar.gz"
    PINNED_0_2_1_SHA256="81927e440e3034bb4f29189fa539dfe098dd97ad813aa0e5bcad4986e8044703"
    ;;
  Linux:aarch64|Linux:arm64)
    ASSET="bge-${VERSION}-linux-aarch64.tar.gz"
    ARCHIVE_TYPE="tar.gz"
    PINNED_0_2_1_SHA256="9bcf9a7ac41881dbaba40fab4134bb75c9cf2484802b271ca4939af0339f9182"
    ;;
  Darwin:arm64|Darwin:x86_64)
    ASSET="bge-${VERSION}-macos-universal.zip"
    ARCHIVE_TYPE="zip"
    PINNED_0_2_1_SHA256="a777fdb6d42186cf20e110e9fb12819fab207f34857a7745dbff2f6fce9adb2c"
    ;;
  *)
    die "Unsupported runner platform: ${OS}/${ARCH}. Supported runners: Linux (x86_64, aarch64) and macOS (arm64, x86_64)."
    ;;
esac

BASE_URL="https://github.com/dotbge/bge-cli/releases/download/v${VERSION}"
TMP_DL="$(mktemp -d)"
chmod 700 "$TMP_DL"
trap 'rm -rf "${TMP_DL:-}"' EXIT

if [ -n "$CUSTOM_SHA256" ]; then
  EXPECTED_SHA256="$CUSTOM_SHA256"
  CHECKSUM_SOURCE="input.sha256"
elif [ "$VERSION" = "0.2.1" ]; then
  EXPECTED_SHA256="$PINNED_0_2_1_SHA256"
  CHECKSUM_SOURCE="pinned-0.2.1"
else
  SUMS_FILE="${TMP_DL}/SHA256SUMS"
  echo "Downloading SHA256SUMS for bge v${VERSION}..."
  curl -fsSL --proto '=https' --tlsv1.2 --retry 3 --retry-delay 2 \
    "${BASE_URL}/SHA256SUMS" -o "$SUMS_FILE" \
    || die "Failed to download ${BASE_URL}/SHA256SUMS"

  EXPECTED_SHA256="$(python3 - "$SUMS_FILE" "$ASSET" <<'PY'
import re, sys
sums_path, asset = sys.argv[1], sys.argv[2]
with open(sums_path, "r", encoding="utf-8") as f:
    for line in f:
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split(None, 1)
        if len(parts) != 2:
            continue
        digest, name = parts[0].lower(), parts[1].lstrip("*").strip()
        if name == asset and re.fullmatch(r"[0-9a-f]{64}", digest):
            print(digest)
            sys.exit(0)
sys.exit(1)
PY
)" || die "Asset '${ASSET}' not found in SHA256SUMS for bge v${VERSION}."
  CHECKSUM_SOURCE="release-SHA256SUMS"
fi

INSTALL_DIR="${RUNNER_TEMP:-/tmp}/dotbge-bge-${VERSION}"
BGE_BIN="${INSTALL_DIR}/bge"
MARKER_FILE="${INSTALL_DIR}/.archive-sha256"

if [ -x "$BGE_BIN" ] && [ -f "$MARKER_FILE" ] && [ "$(cat "$MARKER_FILE")" = "$EXPECTED_SHA256" ]; then
  echo "Reusing verified cached bge v${VERSION} at ${BGE_BIN}"
else
  ARCHIVE_PATH="${TMP_DL}/${ASSET}"
  echo "Downloading ${ASSET} from dotbge/bge-cli v${VERSION}..."
  curl -fsSL --proto '=https' --tlsv1.2 --retry 3 --retry-delay 2 \
    "${BASE_URL}/${ASSET}" -o "$ARCHIVE_PATH" \
    || die "Failed to download ${BASE_URL}/${ASSET}"

  ACTUAL_SHA256="$(sha256_file "$ARCHIVE_PATH")"
  if [ "$ACTUAL_SHA256" != "$EXPECTED_SHA256" ]; then
    die "SHA-256 mismatch for ${ASSET} (${CHECKSUM_SOURCE}): expected ${EXPECTED_SHA256}, got ${ACTUAL_SHA256}"
  fi
  echo "Verified SHA-256 (${CHECKSUM_SOURCE}): ${ACTUAL_SHA256}"

  EXTRACT_DIR="${TMP_DL}/extract"
  mkdir -p "$EXTRACT_DIR"
  if [ "$ARCHIVE_TYPE" = "tar.gz" ]; then
    tar -xzf "$ARCHIVE_PATH" -C "$EXTRACT_DIR"
  else
    if command -v unzip >/dev/null 2>&1; then
      unzip -q "$ARCHIVE_PATH" -d "$EXTRACT_DIR"
    else
      ditto -xk "$ARCHIVE_PATH" "$EXTRACT_DIR"
    fi
  fi

  FOUND_BINS=()
  while IFS= read -r candidate; do
    [ -n "$candidate" ] && FOUND_BINS+=("$candidate")
  done < <(find "$EXTRACT_DIR" -maxdepth 2 -type f -name 'bge' | sort)

  if [ "${#FOUND_BINS[@]}" -ne 1 ]; then
    die "Expected exactly 1 'bge' binary inside ${ASSET}, found ${#FOUND_BINS[@]}."
  fi

  mkdir -p "$INSTALL_DIR"
  install -m 0755 "${FOUND_BINS[0]}" "$BGE_BIN"
  printf '%s' "$EXPECTED_SHA256" > "$MARKER_FILE"
fi

# Verify binary works and report exact CLI version
CAP_JSON="$("$BGE_BIN" capabilities --json)" \
  || die "Installed bge binary failed 'bge capabilities --json'."

CLI_VERSION="$(python3 - "$CAP_JSON" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
if not data.get("ok"):
    sys.exit(1)
ver = data.get("result", {}).get("cliVersion", "")
if not ver:
    sys.exit(1)
print(ver)
PY
)" || die "Failed to parse cliVersion from 'bge capabilities --json'."

echo "Installed bge CLI v${CLI_VERSION} (${BGE_BIN})"

if [ -n "${GITHUB_PATH:-}" ]; then
  printf '%s\n' "$INSTALL_DIR" >> "$GITHUB_PATH"
fi

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  python3 - "$GITHUB_OUTPUT" "$CLI_VERSION" "$BGE_BIN" <<'PY'
import secrets, sys
out_path, cli_ver, bge_bin = sys.argv[1:4]
def write_out(f, key, val):
    delim = f"__BGE_OUT_{secrets.token_hex(12)}__"
    f.write(f"{key}<<{delim}\n{val}\n{delim}\n")
with open(out_path, "a", encoding="utf-8") as f:
    write_out(f, "bge-version", cli_ver)
    write_out(f, "bge-bin", bge_bin)
PY
fi
