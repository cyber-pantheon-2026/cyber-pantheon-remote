#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Cyber Pantheon Remote — Google Play Upload Keystore Generator
# Generates an RSA-2048 upload keystore in .secrets/ (gitignored) and prints
# ready-to-run GitHub Secrets commands for automated signed .aab / .apk builds.
# ==============================================================================

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SECRETS_DIR="${REPO_ROOT}/.secrets"
KEYSTORE_PATH="${SECRETS_DIR}/upload-keystore.jks"
KEY_ALIAS="${ANDROID_KEY_ALIAS:-upload}"

mkdir -p "${SECRETS_DIR}"
chmod 700 "${SECRETS_DIR}"

if ! command -v keytool >/dev/null 2>&1; then
  echo "ERROR: 'keytool' not found. Please install OpenJDK (e.g. sudo apt install openjdk-17-jdk-headless)." >&2
  exit 1
fi

if [[ -f "${KEYSTORE_PATH}" ]]; then
  echo "Keystore already exists at: ${KEYSTORE_PATH}"
  echo "Refusing to overwrite an existing Play Store upload key. Move or delete it manually if you truly want a new key." >&2
  exit 1
fi

STORE_PASS="${ANDROID_KEYSTORE_PASSWORD:-}"
KEY_PASS="${ANDROID_KEY_PASSWORD:-}"

if [[ -z "${STORE_PASS}" ]]; then
  read -rsp "Enter new Keystore password (min 6 chars): " STORE_PASS
  echo
fi
if [[ -z "${KEY_PASS}" ]]; then
  read -rsp "Enter Key password (press Enter to reuse Keystore password): " KEY_PASS
  echo
  KEY_PASS="${KEY_PASS:-${STORE_PASS}}"
fi

keytool -genkeypair \
  -v \
  -keystore "${KEYSTORE_PATH}" \
  -storetype JKS \
  -keyalg RSA \
  -keysize 2048 \
  -validity 10000 \
  -alias "${KEY_ALIAS}" \
  -storepass "${STORE_PASS}" \
  -keypass "${KEY_PASS}" \
  -dname "CN=Cyber Pantheon Production Committee, OU=Engineering, O=Cyber Pantheon, L=Taipei, ST=Taiwan, C=TW"

chmod 600 "${KEYSTORE_PATH}"

cat > "${SECRETS_DIR}/key.properties" <<EOF
storePassword=${STORE_PASS}
keyPassword=${KEY_PASS}
keyAlias=${KEY_ALIAS}
storeFile=${KEYSTORE_PATH}
EOF
chmod 600 "${SECRETS_DIR}/key.properties"

B64_PATH="${SECRETS_DIR}/upload-keystore.jks.base64"
base64 -w 0 "${KEYSTORE_PATH}" > "${B64_PATH}" 2>/dev/null || base64 "${KEYSTORE_PATH}" | tr -d '\n' > "${B64_PATH}"
chmod 600 "${B64_PATH}"

echo
echo "========================================================================"
echo " SUCCESS! Play Store upload keystore generated (gitignored in .secrets/)"
echo "========================================================================"
echo "Keystore : ${KEYSTORE_PATH}"
echo "Alias    : ${KEY_ALIAS}"
echo "Base64   : ${B64_PATH}"
echo
echo "Next step: Upload these 4 secrets to GitHub Actions (Settings -> Secrets -> Actions):"
echo
echo "  gh secret set ANDROID_KEYSTORE_BASE64   -R cyber-pantheon-2026/cyber-pantheon-remote < \"${B64_PATH}\""
echo "  gh secret set ANDROID_KEYSTORE_PASSWORD -R cyber-pantheon-2026/cyber-pantheon-remote --body \"<your-store-password>\""
echo "  gh secret set ANDROID_KEY_ALIAS         -R cyber-pantheon-2026/cyber-pantheon-remote --body \"${KEY_ALIAS}\""
echo "  gh secret set ANDROID_KEY_PASSWORD      -R cyber-pantheon-2026/cyber-pantheon-remote --body \"<your-key-password>\""
echo
echo "IMPORTANT: Back up ${KEYSTORE_PATH} securely offline (e.g. password manager / encrypted USB)."
echo "NEVER commit .secrets/, *.jks, or key.properties to Git!"
