#!/usr/bin/env pwsh

param(
    [switch]$DownloadOnly
)

$ErrorActionPreference = "Stop"

$VERSION = "v1.0.171"
$BASE_URL = "https://aikido-local-scanner.s3.eu-west-1.amazonaws.com/$VERSION"

# SHA-256 of each platform's zip for $VERSION. Update these together with VERSION.
$EXPECTED_SHA256_BY_PLATFORM = @{
    "windows_X86_64" = "b1f32078c7193d3ce12af5f55e01db4ddfdbef51654c7195f5d36e68108efcfd"
    "windows_ARM64"  = "c553ee2ad13006a5e9aedb28f409c9b77db27a2bd98a975a1a0b35e7c59e8847"
}
$INSTALL_DIR = Join-Path $env:USERPROFILE ".local\bin"
$GLOBAL_HOOKS_DIR = Join-Path $env:USERPROFILE ".git-hooks"

# Version of the hook snippet this script writes. Bumping it makes the installer
# replace an older snippet instead of leaving it in place.
$HOOK_VERSION = "2"

Write-Host "Detecting platform and architecture..." -ForegroundColor Cyan

# Detect architecture using environment variable
$ARCH = $env:PROCESSOR_ARCHITECTURE

Write-Host "Detected architecture: $ARCH" -ForegroundColor Gray

# Check architecture and set platform
if ($ARCH -eq "AMD64" -or $ARCH -eq "x64") {
    $PLATFORM = "windows_X86_64"
}
elseif ($ARCH -eq "ARM64") {
    $PLATFORM = "windows_ARM64"
}
else {
    Write-Error "Unsupported Windows architecture: $ARCH. Only x64 and ARM64 are supported."
    exit 1
}

$DOWNLOAD_URL = "$BASE_URL/$PLATFORM/aikido-pre-commit-local-scanner.zip"
$BINARY_NAME = "aikido-local-scanner.exe"

Write-Host "Downloading aikido-local-scanner for $PLATFORM..." -ForegroundColor Cyan
Write-Host "URL: $DOWNLOAD_URL" -ForegroundColor Gray

# Create temporary directory
$TMP_DIR = Join-Path $env:TEMP ([System.Guid]::NewGuid().ToString())
New-Item -ItemType Directory -Path $TMP_DIR | Out-Null

try {
    # Download the zip file
    $zipPath = Join-Path $TMP_DIR "aikido-local-scanner.zip"
    
    try {
        # Try BITS first (fastest and most reliable on Windows)
        if (Get-Command Start-BitsTransfer -ErrorAction SilentlyContinue) {
            Import-Module BitsTransfer
            Start-BitsTransfer -Source $DOWNLOAD_URL -Destination $zipPath -ErrorAction Stop
        }
        else {
            # Fallback to WebClient
            $webClient = New-Object System.Net.WebClient
            $webClient.DownloadFile($DOWNLOAD_URL, $zipPath)
            if ($webClient) { $webClient.Dispose() }
        }
    }
    catch {
        Write-Error "Failed to download file: $_"
        exit 1
    }

    Write-Host "Verifying checksum..." -ForegroundColor Cyan
    $expectedSha256 = $EXPECTED_SHA256_BY_PLATFORM[$PLATFORM]
    $actualSha256 = (Get-FileHash -Path $zipPath -Algorithm SHA256).Hash
    if ($actualSha256 -ne $expectedSha256) {
        Write-Host "Checksum mismatch for the downloaded scanner. Aborting installation." -ForegroundColor Red
        Write-Host "Expected: $expectedSha256" -ForegroundColor Red
        Write-Host "Actual:   $actualSha256" -ForegroundColor Red
        exit 1
    }

    Write-Host "Extracting binary..." -ForegroundColor Cyan
    Expand-Archive -Path $zipPath -DestinationPath $TMP_DIR -Force

    # Create install directory if it doesn't exist
    if (-not (Test-Path $INSTALL_DIR)) {
       New-Item -ItemType Directory -Path $INSTALL_DIR -Force | Out-Null
    }

    # Move binary to install location
    Write-Host "Installing to $INSTALL_DIR\$BINARY_NAME..." -ForegroundColor Cyan
    $sourceBinary = Join-Path $TMP_DIR $BINARY_NAME
    $destBinary = Join-Path $INSTALL_DIR $BINARY_NAME
    
    Move-Item -Path $sourceBinary -Destination $destBinary -Force

    # If download-only mode, exit after installing the binary
    if ($DownloadOnly) {
        Write-Host ""
        Write-Host "Download complete!" -ForegroundColor Green
        Write-Host ""
        Write-Host "The aikido-local-scanner binary is installed at: $destBinary" -ForegroundColor White
        Write-Host ""
        Write-Host "Note: Git hooks were not configured. Use without -DownloadOnly to set up hooks." -ForegroundColor Yellow
        exit 0
    }

    # Determine which hooks directory to use
    # If core.hooksPath is already set, use that; otherwise use our default
    $currentHooksPath = git config --global core.hooksPath 2>$null
    if ($currentHooksPath) {
        $ACTUAL_HOOKS_DIR = $currentHooksPath
        Write-Host "Using existing git hooks directory: $ACTUAL_HOOKS_DIR" -ForegroundColor Yellow
    }
    else {
        $ACTUAL_HOOKS_DIR = $GLOBAL_HOOKS_DIR
        # Configure git to use global hooks directory
        $globalHooksDirUnix = $GLOBAL_HOOKS_DIR -replace '\\', '/'
        git config --global core.hooksPath $globalHooksDirUnix
        Write-Host "Configured git to use global hooks from: $GLOBAL_HOOKS_DIR" -ForegroundColor Green
        Write-Host "Note: core.hooksPath replaces .git/hooks for every repository on this" -ForegroundColor Yellow
        Write-Host "machine. The pre-commit hook installed below calls each repository's own" -ForegroundColor Yellow
        Write-Host "pre-commit hook, so those keep working." -ForegroundColor Yellow
    }

    # Create hooks directory if it doesn't exist
    if (-not (Test-Path $ACTUAL_HOOKS_DIR)) {
        New-Item -ItemType Directory -Path $ACTUAL_HOOKS_DIR -Force | Out-Null
    }

    $HOOK_SCRIPT = Join-Path $ACTUAL_HOOKS_DIR "pre-commit"

    # Convert Windows path to Unix-style path for the hook
    $destBinaryUnix = $destBinary -replace '\\', '/'
    $actualHooksDirUnix = $ACTUAL_HOOKS_DIR -replace '\\', '/'
    
    # Create aikido snippet
    $aikidoSnippet = @"
# --- Aikido local scanner ---
# aikido-hook-version: $HOOK_VERSION
# Run the repository's own pre-commit hook first, so a local hook that formats
# or re-stages files does so before the aikido scan.
REPO_GIT_DIR="`$(git rev-parse --git-common-dir 2>/dev/null)"
REPO_PRE_COMMIT_HOOK="`${REPO_GIT_DIR:-.git}/hooks/pre-commit"
if [ -x "`$REPO_PRE_COMMIT_HOOK" ]; then
    "`$REPO_PRE_COMMIT_HOOK" "`$@" || exit `$?
fi
[ -x "$destBinaryUnix" ] || { echo "Aikido Local Scanner is missing. Find install instructions at https://help.aikido.dev/code-scanning/local-code-scanning/aikido-secrets-pre-commit-hook"; exit 1; }
REPO_ROOT="`$(git rev-parse --show-toplevel)"
"$destBinaryUnix" pre-commit-scan "`$REPO_ROOT"
# --- End Aikido local scanner ---
"@

    # Check for existing pre-commit hook
    if (Test-Path $HOOK_SCRIPT) {
        $existingContent = Get-Content $HOOK_SCRIPT -Raw
        
        # Check if aikido scanner is already in the hook
        if ($existingContent -match "Aikido local scanner") {
            $versionMarker = '(?m)^# aikido-hook-version: ' + [regex]::Escape($HOOK_VERSION) + '$'
            if ($existingContent -match $versionMarker) {
                Write-Host "Aikido scanner already present and up to date. No changes made." -ForegroundColor Yellow
                exit 0
            }

            Write-Host "Replacing Aikido pre-commit snippet..." -ForegroundColor Cyan

            $hasStartMarker = ($existingContent -match '(?m)^# --- Aikido local scanner ---\r?$')
            $hasEndMarker = ($existingContent -match '(?m)^# --- End Aikido local scanner ---\r?$')
            if (-not $hasStartMarker -or -not $hasEndMarker) {
                Write-Host "The Aikido markers in $HOOK_SCRIPT are incomplete." -ForegroundColor Red
                Write-Host "Aborting so nothing is destroyed. Clean up the hook manually and re-run." -ForegroundColor Red
                exit 1
            }

            $pattern = '(?s)# --- Aikido local scanner ---.*?# --- End Aikido local scanner ---\r?\n?'
            $existingContent = $existingContent -replace $pattern, ''
        }
        
        # Append aikido scanner to existing hook
        $hookContent = $existingContent.TrimEnd() + "`n" + $aikidoSnippet
    }
    else {
        Write-Host "Installing global pre-commit hook..." -ForegroundColor Cyan
        
        $hookContent = @"
#!/bin/sh
$aikidoSnippet
"@
    }

    Set-Content -Path $HOOK_SCRIPT -Value $hookContent -NoNewline
    
    Write-Host ""
    Write-Host "Installation complete!" -ForegroundColor Green
    Write-Host ""
    Write-Host "The aikido-local-scanner binary is installed at: $destBinary" -ForegroundColor White
    Write-Host "The global pre-commit hook is installed at: $HOOK_SCRIPT" -ForegroundColor White
    Write-Host "Git is configured to use global hooks from: $ACTUAL_HOOKS_DIR" -ForegroundColor White
    Write-Host ""
    Write-Host "The hook will now run automatically for all your Git repositories." -ForegroundColor White
}
finally {
    # Cleanup temporary directory
    if (Test-Path $TMP_DIR) {
        Remove-Item -Path $TMP_DIR -Recurse -Force -ErrorAction SilentlyContinue
    }
}

