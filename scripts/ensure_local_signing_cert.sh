#!/usr/bin/env bash
set -euo pipefail

SIGN_DIR="$HOME/.config/lark-predict/signing"
KC_PATH="$SIGN_DIR/lark-predict-signing.keychain-db"
PASS_FILE="$SIGN_DIR/.keychain-pass"
CERT_CN="LarkPredict Local Signer"

pick_openssl() {
  if [[ -x "/opt/homebrew/bin/openssl" ]]; then
    printf '%s\n' "/opt/homebrew/bin/openssl"
  elif command -v openssl >/dev/null 2>&1; then
    command -v openssl
  else
    echo "Error: openssl binary not found." >&2
    exit 1
  fi
}

extract_cert_sha1() {
  security find-certificate -c "$CERT_CN" -Z "$KC_PATH" 2>/dev/null \
    | awk '/SHA-1 hash:/ {print toupper($NF); exit}'
}

has_signing_identity() {
  local sha1="$1"
  [[ -n "$sha1" ]] || return 1
  security find-identity -p codesigning "$KC_PATH" 2>/dev/null | grep -qi "$sha1"
}

OPENSSL_BIN="$(pick_openssl)"

if [[ -f "$KC_PATH" && -f "$PASS_FILE" ]]; then
  KC_PASS="$(cat "$PASS_FILE")"
  if [[ -n "$KC_PASS" ]] && security unlock-keychain -p "$KC_PASS" "$KC_PATH" >/dev/null 2>&1; then
    EXISTING_SHA1="$(extract_cert_sha1 || true)"
    if has_signing_identity "$EXISTING_SHA1"; then
      printf 'SIGN_KEYCHAIN=%s\n' "$KC_PATH"
      printf 'SIGN_SHA1=%s\n' "$EXISTING_SHA1"
      exit 0
    fi
  fi
fi

mkdir -p "$SIGN_DIR"
chmod 700 "$SIGN_DIR"

KC_PASS="$("$OPENSSL_BIN" rand -hex 32)"
umask 077
printf '%s' "$KC_PASS" > "$PASS_FILE"
chmod 600 "$PASS_FILE"

WORK_DIR="$(mktemp -d /tmp/lark-predict-sign.XXXXXX)"
chmod 700 "$WORK_DIR"
cleanup() {
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

cat > "$WORK_DIR/cert.cnf" <<'CNF_EOF'
[req]
distinguished_name = dn
x509_extensions = v3_codesign
prompt = no

[dn]
CN = LarkPredict Local Signer

[v3_codesign]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
CNF_EOF

"$OPENSSL_BIN" req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -config "$WORK_DIR/cert.cnf" \
  -keyout "$WORK_DIR/signer.key" \
  -out "$WORK_DIR/signer.crt" >/dev/null 2>&1

P12_PASS="$("$OPENSSL_BIN" rand -hex 24)"
printf '%s' "$P12_PASS" > "$WORK_DIR/p12.pass"
chmod 600 "$WORK_DIR/p12.pass"

P12_ARGS=(
  pkcs12 -export
  -in "$WORK_DIR/signer.crt"
  -inkey "$WORK_DIR/signer.key"
  -out "$WORK_DIR/signer.p12"
  -passout "file:$WORK_DIR/p12.pass"
)
if "$OPENSSL_BIN" version | grep -q '^OpenSSL 3'; then
  P12_ARGS+=(-legacy)
fi
"$OPENSSL_BIN" "${P12_ARGS[@]}" >/dev/null 2>&1

rm -f "$KC_PATH"
security create-keychain -p "$KC_PASS" "$KC_PATH" >/dev/null
chmod 600 "$KC_PATH"
security set-keychain-settings "$KC_PATH" >/dev/null
security unlock-keychain -p "$KC_PASS" "$KC_PATH" >/dev/null
security import "$WORK_DIR/signer.p12" -k "$KC_PATH" -P "$P12_PASS" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KC_PASS" "$KC_PATH" >/dev/null

CERT_SHA1="$(extract_cert_sha1 || true)"
if ! has_signing_identity "$CERT_SHA1"; then
  echo "Error: failed to verify imported code-signing identity in $KC_PATH" >&2
  exit 1
fi

printf 'SIGN_KEYCHAIN=%s\n' "$KC_PATH"
printf 'SIGN_SHA1=%s\n' "$CERT_SHA1"
