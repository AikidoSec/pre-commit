#!/bin/bash

set -e

VERSION="v1.0.170"
BASE_URL="https://aikido-local-scanner.s3.eu-west-1.amazonaws.com/${VERSION}"
INSTALL_DIR="${HOME}/.local/bin"
HOOK_SCRIPT='.git/hooks/pre-commit'

echo "🔍 Detecting platform and architecture..."

# Detect OS / Arch
OS="$(uname -s)"
ARCH="$(uname -m)"

case "$OS" in
  Linux*)
    case "$ARCH" in
      aarch64|arm64) PLATFORM="linux_ARM64" ;;
      x86_64) PLATFORM="linux_X86_64" ;;
      *) echo "Unsupported Linux architecture: $ARCH" >&2; exit 1 ;;
    esac
    ;;
  Darwin*)
    case "$ARCH" in
      arm64) PLATFORM="darwin_ARM64" ;;
      *) echo "Unsupported macOS architecture: $ARCH" >&2; exit 1 ;;
    esac
    ;;
  MINGW*|MSYS*|CYGWIN*)
    PLATFORM="windows_X86_64"
    ;;
  *)
    echo "Unsupported OS: $OS" >&2; exit 1 ;;
esac

# SHA-256 of each platform's zip for ${VERSION}. Update these together with VERSION.
case "$PLATFORM" in
  linux_ARM64)    EXPECTED_SHA256="5189137794c533d8a0e38bd7b82b50fd01a8c08b0c46644b1935d59b5c184990" ;;
  linux_X86_64)   EXPECTED_SHA256="b375654ed2175e6de973026c3b45ead9691f9f060cd67c26f24dd497f7193d68" ;;
  darwin_ARM64)   EXPECTED_SHA256="9acad3c20733de1ae44a64acc4f8096ddc2a619cc7e36cd60c7f0d51650ddc93" ;;
  windows_X86_64) EXPECTED_SHA256="e69af3bcd30b874f25f07047d48a656d31f638d19c7f3625a0caec4f05ad685c" ;;
esac

DOWNLOAD_URL="${BASE_URL}/${PLATFORM}/aikido-pre-commit-local-scanner.zip"
BINARY_NAME="aikido-local-scanner"

if [ "${PLATFORM}" = "windows_X86_64" ]; then
    BINARY_NAME="${BINARY_NAME}.exe"
fi

echo "📥 Downloading aikido-local-scanner for ${PLATFORM}_${ARCH_TYPE}..."
echo "   URL: ${DOWNLOAD_URL}"

# Create temporary directory
TMP_DIR="$(mktemp -d)"
trap "rm -rf ${TMP_DIR}" EXIT

# Download the zip file
if command -v curl &> /dev/null; then
    curl -fL -o "${TMP_DIR}/aikido-local-scanner.zip" "${DOWNLOAD_URL}"
elif command -v wget &> /dev/null; then
    wget -O "${TMP_DIR}/aikido-local-scanner.zip" "${DOWNLOAD_URL}"
else
    echo "❌ Neither curl nor wget found. Please install one of them."
    exit 1
fi

echo "🔐 Verifying checksum..."
if command -v sha256sum &> /dev/null; then
    ACTUAL_SHA256="$(sha256sum "${TMP_DIR}/aikido-local-scanner.zip" | awk '{print $1}')"
elif command -v shasum &> /dev/null; then
    ACTUAL_SHA256="$(shasum -a 256 "${TMP_DIR}/aikido-local-scanner.zip" | awk '{print $1}')"
else
    echo "❌ Neither sha256sum nor shasum found. Cannot verify the download." >&2
    exit 1
fi

if [ "${ACTUAL_SHA256}" != "${EXPECTED_SHA256}" ]; then
    echo "❌ Checksum mismatch for the downloaded scanner. Aborting installation." >&2
    echo "   Expected: ${EXPECTED_SHA256}" >&2
    echo "   Actual:   ${ACTUAL_SHA256}" >&2
    exit 1
fi

echo "📦 Extracting binary..."
unzip -q "${TMP_DIR}/aikido-local-scanner.zip" -d "${TMP_DIR}"

# Create install directory if it doesn't exist
mkdir -p "${INSTALL_DIR}"

# Move binary to install location
echo "📁 Installing to ${INSTALL_DIR}/${BINARY_NAME}..."
mv "${TMP_DIR}/${BINARY_NAME}" "${INSTALL_DIR}/${BINARY_NAME}"
chmod +x "${INSTALL_DIR}/${BINARY_NAME}"

# Check if we're in a git repository
if [ ! -d .git ]; then
    echo "❌ Not in a git repository root. Please run this script from the repository root."
    exit 1
fi

# Create hooks directory if it doesn't exist
mkdir -p .git/hooks

AIKIDO_SNIPPET=$(cat << EOF
# --- Aikido local scanner ---
[ -x "${INSTALL_DIR}/${BINARY_NAME}" ] || { echo "Aikido Local Scanner is missing. Find install instructions at https://help.aikido.dev/code-scanning/local-code-scanning/aikido-secrets-pre-commit-hook"; exit 1; }
REPO_ROOT="\$(git rev-parse --show-toplevel)"
"${INSTALL_DIR}/${BINARY_NAME}" pre-commit-scan "\$REPO_ROOT"
# --- End Aikido local scanner ---
EOF
)

# If no hook exists, create a new one
if [ ! -f "${HOOK_SCRIPT}" ]; then
    echo "#!/bin/sh" > "${HOOK_SCRIPT}"
    echo "${AIKIDO_SNIPPET}" >> "${HOOK_SCRIPT}"
    chmod +x "${HOOK_SCRIPT}"

    echo "✅ Installation complete!"
    echo ""
    echo "The aikido-local-scanner binary is installed at: ${INSTALL_DIR}/${BINARY_NAME}"
    echo "The pre-commit hook is installed at: ${HOOK_SCRIPT}"
    echo ""
    echo "You can now commit files and the scanner will run automatically."
    exit 0
fi

# Hook exists → check if Aikido is already inside
if grep -q "Aikido local scanner" "${HOOK_SCRIPT}"; then
    echo "ℹ️ Aikido scanner already present in pre-commit hook. No changes made."
    exit 0
fi

# Append Aikido section to existing hook
echo "" >> "${HOOK_SCRIPT}"
echo "${AIKIDO_SNIPPET}" >> "${HOOK_SCRIPT}"
chmod +x "${HOOK_SCRIPT}"

echo "✅ Installation complete!"
echo ""