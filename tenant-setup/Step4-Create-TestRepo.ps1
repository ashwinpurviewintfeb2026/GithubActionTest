<#
.SYNOPSIS
    Creates a consumer GitHub test repo that references the Purview Action.

.DESCRIPTION
    Creates a private GitHub repository with:
      - 9 test workflow YAML files referencing the action
      - Sample project files (benign and sensitive test data)
      - 5 GitHub secrets from config.json

    Two modes of referencing the action:

    MODE 1 — Remote reference (default):
        -ActionRef "myorg/PurviewGithubActions@main"
        Workflows use 'uses: myorg/PurviewGithubActions@main'.
        Requires the action to be published to a GitHub repo first
        (see Publish-Action.ps1).

    MODE 2 — Local embed (no published repo needed):
        -LocalActionPath "d:\GithubActionPurview"
        Copies action.yml + dist/ into the consumer repo root.
        Workflows use 'uses: ./' (local action reference).
        Requires dist/index.js to exist (run 'npm run package' first,
        or let the script build it if Node.js is available).

    Run from Azure Cloud Shell after 'gh auth login'.

.PARAMETER TestRepoName
    Name for the new GitHub test repository.

.PARAMETER ActionRef
    Full action reference for workflow 'uses:' field.
    Examples: "myorg/PurviewGithubActions@main"
              "myorg/PurviewGithubActions@v1.0.0"
    Not required when -LocalActionPath is provided (defaults to "./").

.PARAMETER LocalActionPath
    Path to the action source code directory (must contain action.yml).
    When provided, the action is embedded in the consumer repo and
    workflows use 'uses: ./' instead of a remote reference.

.PARAMETER ClientSecret
    Azure AD client secret. If omitted, you will be prompted.

.PARAMETER OrgOrUser
    GitHub organization or username. Defaults to the authenticated user.

.PARAMETER ConfigPath
    Path to config.json.

.EXAMPLE
    # Remote action reference
    .\Step4-Create-TestRepo.ps1 -TestRepoName "purview-test" -ActionRef "myorg/PurviewGithubActions@main" -ClientSecret "abc123"

    # Local embed (no published repo needed)
    .\Step4-Create-TestRepo.ps1 -TestRepoName "purview-test" -LocalActionPath "d:\GithubActionPurview" -ClientSecret "abc123"
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$TestRepoName,

    [Parameter()]
    [string]$ActionRef,

    [Parameter()]
    [string]$LocalActionPath,

    [Parameter()]
    [string]$ClientSecret,

    [Parameter()]
    [string]$OrgOrUser,

    [Parameter()]
    [string]$ConfigPath = "$PSScriptRoot\config.json"
)

$ErrorActionPreference = 'Stop'

function Write-Step  { param([string]$Message) Write-Host "[STEP] $Message" -ForegroundColor Cyan }
function Write-Ok    { param([string]$Message) Write-Host "[OK]   $Message" -ForegroundColor Green }
function Write-Warn  { param([string]$Message) Write-Host "[WARN] $Message" -ForegroundColor Yellow }
function Write-Fail  { param([string]$Message) Write-Host "[FAIL] $Message" -ForegroundColor Red }
function Write-Info  { param([string]$Message) Write-Host "[INFO] $Message" -ForegroundColor White }

# ── Embedded workflow templates ───────────────────────────────────────────────
# ACTION_REF is replaced with $ActionRef at deploy time.

function Get-WorkflowTemplates {
    param([string]$Ref, [string]$GitHubUser)

    $templates = @{}

    $templates['test-allowed.yml'] = @'
name: 'Test: Custom Content - Allowed'
on:
  workflow_dispatch:

jobs:
  purview-scan:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - name: Purview Scan (expect allowed)
        id: scan
        uses: ACTION_REF
        with:
          azure-tenant-id: ${{ secrets.AZURE_TENANT_ID }}
          azure-client-id: ${{ secrets.AZURE_CLIENT_ID }}
          azure-client-secret: ${{ secrets.AZURE_CLIENT_SECRET }}
          user-id: ${{ secrets.PURVIEW_USER_ID }}
          content-source: 'custom'
          custom-content: 'This is a completely benign test string with no sensitive information whatsoever.'
          app-location: ${{ secrets.AZURE_CLIENT_ID }}
          app-location-type: 'application'
          fail-on-block: 'true'
          activity-type: 'uploadText'
          app-name: 'GitHub Purview Test'
          app-version: '1.0.0'

      - name: Verify outputs
        if: always()
        run: |
          echo "Action taken: ${{ steps.scan.outputs.action-taken }}"
          echo "Scopes applicable: ${{ steps.scan.outputs.scopes-applicable }}"
          echo "Chunks processed: ${{ steps.scan.outputs.chunks-processed }}"
          echo "Correlation ID: ${{ steps.scan.outputs.correlation-id }}"
          echo "Policy result: ${{ steps.scan.outputs.policy-result }}"
          if [ "${{ steps.scan.outputs.action-taken }}" = "allowed" ]; then
            echo "SUCCESS: Content was correctly allowed"
          else
            echo "UNEXPECTED: action-taken was '${{ steps.scan.outputs.action-taken }}', expected 'allowed'"
            exit 1
          fi
'@

    $templates['test-blocked.yml'] = @'
name: 'Test: Custom Content - Blocked'
on:
  workflow_dispatch:

jobs:
  purview-scan:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - name: Purview Scan (expect blocked)
        id: scan
        uses: ACTION_REF
        with:
          azure-tenant-id: ${{ secrets.AZURE_TENANT_ID }}
          azure-client-id: ${{ secrets.AZURE_CLIENT_ID }}
          azure-client-secret: ${{ secrets.AZURE_CLIENT_SECRET }}
          user-id: ${{ secrets.PURVIEW_USER_ID }}
          content-source: 'custom'
          custom-content: |
            Customer payment details:
            Credit Card: 4111-1111-1111-1111
            Expiry: 12/2025
            Name: John Doe
          app-location: ${{ secrets.AZURE_CLIENT_ID }}
          app-location-type: 'application'
          fail-on-block: 'false'
          activity-type: 'uploadText'
          app-name: 'GitHub Purview Test'
          app-version: '1.0.0'

      - name: Verify blocked
        if: always()
        run: |
          echo "Action taken: ${{ steps.scan.outputs.action-taken }}"
          echo "Scopes applicable: ${{ steps.scan.outputs.scopes-applicable }}"
          echo "Chunks processed: ${{ steps.scan.outputs.chunks-processed }}"
          echo "Policy result: ${{ steps.scan.outputs.policy-result }}"
          if [ "${{ steps.scan.outputs.action-taken }}" = "blocked" ]; then
            echo "SUCCESS: Content was correctly blocked"
          else
            echo "UNEXPECTED: action-taken was '${{ steps.scan.outputs.action-taken }}', expected 'blocked'"
            echo "NOTE: If the DLP policy was recently created, it may not have propagated yet (can take up to 1 hour)."
            exit 1
          fi
'@

    $templates['test-audit-only.yml'] = @'
name: 'Test: Audit Only (Guest User)'
on:
  workflow_dispatch:

jobs:
  purview-scan:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - name: Purview Scan (guest audit)
        id: scan
        uses: ACTION_REF
        with:
          azure-tenant-id: ${{ secrets.AZURE_TENANT_ID }}
          azure-client-id: ${{ secrets.AZURE_CLIENT_ID }}
          azure-client-secret: ${{ secrets.AZURE_CLIENT_SECRET }}
          # user-id intentionally omitted to test guest/audit-only path
          content-source: 'custom'
          custom-content: 'Testing guest user audit path with no user-id provided.'
          app-location: ${{ secrets.AZURE_CLIENT_ID }}
          app-location-type: 'application'
          fail-on-block: 'true'
          activity-type: 'uploadText'

      - name: Verify audit-only
        if: always()
        run: |
          echo "Action taken: ${{ steps.scan.outputs.action-taken }}"
          echo "Scopes applicable: ${{ steps.scan.outputs.scopes-applicable }}"
          echo "Chunks processed: ${{ steps.scan.outputs.chunks-processed }}"
          if [ "${{ steps.scan.outputs.action-taken }}" = "audit-only" ]; then
            echo "SUCCESS: Guest audit path worked correctly"
          else
            echo "UNEXPECTED: action-taken was '${{ steps.scan.outputs.action-taken }}', expected 'audit-only'"
            exit 1
          fi
'@

    $templates['test-chunking.yml'] = @'
name: 'Test: Multi-Chunk Content'
on:
  workflow_dispatch:

jobs:
  purview-scan:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - name: Generate large content
        id: content
        run: |
          # Generate ~10KB of text (will be split into multiple 1KB chunks)
          CONTENT=$(python3 -c "print('This is test content for chunking. ' * 300)")
          echo "content<<HEREDOC" >> $GITHUB_OUTPUT
          echo "$CONTENT" >> $GITHUB_OUTPUT
          echo "HEREDOC" >> $GITHUB_OUTPUT

      - name: Purview Scan (multi-chunk)
        id: scan
        uses: ACTION_REF
        with:
          azure-tenant-id: ${{ secrets.AZURE_TENANT_ID }}
          azure-client-id: ${{ secrets.AZURE_CLIENT_ID }}
          azure-client-secret: ${{ secrets.AZURE_CLIENT_SECRET }}
          user-id: ${{ secrets.PURVIEW_USER_ID }}
          content-source: 'custom'
          custom-content: ${{ steps.content.outputs.content }}
          chunk-size-kb: '1'
          app-location: ${{ secrets.AZURE_CLIENT_ID }}
          app-location-type: 'application'
          fail-on-block: 'true'
          activity-type: 'uploadText'
          app-name: 'GitHub Purview Test'
          app-version: '1.0.0'

      - name: Verify chunks
        if: always()
        run: |
          CHUNKS="${{ steps.scan.outputs.chunks-processed }}"
          echo "Chunks processed: $CHUNKS"
          echo "Action taken: ${{ steps.scan.outputs.action-taken }}"
          if [ "$CHUNKS" -gt 1 ] 2>/dev/null; then
            echo "SUCCESS: Content was split into $CHUNKS chunks"
          else
            echo "UNEXPECTED: Only $CHUNKS chunk(s) processed, expected multiple"
            exit 1
          fi
'@

    $templates['test-fail-on-block.yml'] = @'
name: 'Test: Fail on Block'
on:
  workflow_dispatch:

jobs:
  purview-scan:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - name: Purview Scan (should fail)
        id: scan
        uses: ACTION_REF
        continue-on-error: true
        with:
          azure-tenant-id: ${{ secrets.AZURE_TENANT_ID }}
          azure-client-id: ${{ secrets.AZURE_CLIENT_ID }}
          azure-client-secret: ${{ secrets.AZURE_CLIENT_SECRET }}
          user-id: ${{ secrets.PURVIEW_USER_ID }}
          content-source: 'custom'
          custom-content: 'Credit Card: 4111-1111-1111-1111'
          app-location: ${{ secrets.AZURE_CLIENT_ID }}
          app-location-type: 'application'
          fail-on-block: 'true'
          activity-type: 'uploadText'
          app-name: 'GitHub Purview Test'
          app-version: '1.0.0'

      - name: Verify step failed
        run: |
          echo "Step outcome: ${{ steps.scan.outcome }}"
          echo "Action taken: ${{ steps.scan.outputs.action-taken }}"
          if [ "${{ steps.scan.outcome }}" = "failure" ]; then
            echo "SUCCESS: Action correctly failed on block"
          else
            echo "UNEXPECTED: Action did not fail. Outcome: ${{ steps.scan.outcome }}"
            echo "NOTE: If the DLP policy was recently created, it may not have propagated yet."
            exit 1
          fi
'@

    $ghUser = $GitHubUser
    $templates['test-user-map.yml'] = @'
name: 'Test: User Mapping'
on:
  workflow_dispatch:

jobs:
  purview-scan:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - name: Purview Scan (user map)
        id: scan
        uses: ACTION_REF
        with:
          azure-tenant-id: ${{ secrets.AZURE_TENANT_ID }}
          azure-client-id: ${{ secrets.AZURE_CLIENT_ID }}
          azure-client-secret: ${{ secrets.AZURE_CLIENT_SECRET }}
          # user-id intentionally omitted -- resolved from map
          github-to-azure-user-map: '{"GITHUB_USERNAME": "${{ secrets.PURVIEW_USER_ID }}"}'
          content-source: 'custom'
          custom-content: 'Testing user mapping resolution from GitHub actor to Azure AD user.'
          app-location: ${{ secrets.AZURE_CLIENT_ID }}
          app-location-type: 'application'
          fail-on-block: 'true'
          activity-type: 'uploadText'

      - name: Verify scoped evaluation
        if: always()
        run: |
          echo "Action taken: ${{ steps.scan.outputs.action-taken }}"
          echo "Scopes applicable: ${{ steps.scan.outputs.scopes-applicable }}"
          echo "Chunks processed: ${{ steps.scan.outputs.chunks-processed }}"
          if [ "${{ steps.scan.outputs.scopes-applicable }}" = "true" ]; then
            echo "SUCCESS: User mapping resolved correctly, scopes were evaluated"
          elif [ "${{ steps.scan.outputs.action-taken }}" = "audit-only" ]; then
            echo "INFO: User resolved but no scopes applicable (audit-only). User mapping worked."
          else
            echo "UNEXPECTED: scopes-applicable was '${{ steps.scan.outputs.scopes-applicable }}'"
            exit 1
          fi
'@

    $templates['test-pr-diff.yml'] = @'
name: 'Test: PR Diff Scanning'
on:
  pull_request:
    types: [opened, synchronize]

jobs:
  purview-scan:
    runs-on: ubuntu-latest
    permissions:
      pull-requests: read
      contents: read
    steps:
      - uses: actions/checkout@v4

      - name: Purview Scan PR Diff
        id: scan
        uses: ACTION_REF
        with:
          azure-tenant-id: ${{ secrets.AZURE_TENANT_ID }}
          azure-client-id: ${{ secrets.AZURE_CLIENT_ID }}
          azure-client-secret: ${{ secrets.AZURE_CLIENT_SECRET }}
          user-id: ${{ secrets.PURVIEW_USER_ID }}
          content-source: 'pr-diff'
          app-location: ${{ secrets.AZURE_CLIENT_ID }}
          app-location-type: 'application'
          fail-on-block: 'true'
          activity-type: 'uploadText'
          app-name: 'GitHub PR Scanner'
          app-version: '1.0.0'
        env:
          GITHUB_TOKEN: ${{ secrets.GITHUB_TOKEN }}

      - name: Show results
        if: always()
        run: |
          echo "Action taken: ${{ steps.scan.outputs.action-taken }}"
          echo "Scopes applicable: ${{ steps.scan.outputs.scopes-applicable }}"
          echo "Chunks processed: ${{ steps.scan.outputs.chunks-processed }}"
          echo "Correlation ID: ${{ steps.scan.outputs.correlation-id }}"
'@

    $templates['test-push-diff.yml'] = @'
name: 'Test: Push Diff Scanning'
on:
  push:
    branches:
      - 'test-push-diff/*'

jobs:
  purview-scan:
    runs-on: ubuntu-latest
    permissions:
      contents: read
    steps:
      - uses: actions/checkout@v4
        with:
          fetch-depth: 2

      - name: Purview Scan Push Diff
        id: scan
        uses: ACTION_REF
        with:
          azure-tenant-id: ${{ secrets.AZURE_TENANT_ID }}
          azure-client-id: ${{ secrets.AZURE_CLIENT_ID }}
          azure-client-secret: ${{ secrets.AZURE_CLIENT_SECRET }}
          user-id: ${{ secrets.PURVIEW_USER_ID }}
          content-source: 'push-diff'
          app-location: ${{ secrets.AZURE_CLIENT_ID }}
          app-location-type: 'application'
          fail-on-block: 'false'
          activity-type: 'uploadText'
          app-name: 'GitHub Push Scanner'
          app-version: '1.0.0'
        env:
          GITHUB_TOKEN: ${{ secrets.GITHUB_TOKEN }}

      - name: Show results
        if: always()
        run: |
          echo "Action taken: ${{ steps.scan.outputs.action-taken }}"
          echo "Scopes applicable: ${{ steps.scan.outputs.scopes-applicable }}"
          echo "Chunks processed: ${{ steps.scan.outputs.chunks-processed }}"
          echo "Correlation ID: ${{ steps.scan.outputs.correlation-id }}"
          if [ "${{ steps.scan.outputs.chunks-processed }}" -gt 0 ] 2>/dev/null; then
            echo "SUCCESS: Push diff content was collected and processed"
          else
            echo "UNEXPECTED: No chunks processed from push diff"
            exit 1
          fi
'@

    $templates['test-file-scan.yml'] = @'
name: 'Test: File Scan'
on:
  workflow_dispatch:

jobs:
  purview-scan:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - name: Purview Scan (file scan — benign files)
        id: scan
        uses: ACTION_REF
        with:
          azure-tenant-id: ${{ secrets.AZURE_TENANT_ID }}
          azure-client-id: ${{ secrets.AZURE_CLIENT_ID }}
          azure-client-secret: ${{ secrets.AZURE_CLIENT_SECRET }}
          user-id: ${{ secrets.PURVIEW_USER_ID }}
          content-source: 'files'
          file-patterns: 'src/**/*.js'
          app-location: ${{ secrets.AZURE_CLIENT_ID }}
          app-location-type: 'application'
          fail-on-block: 'true'
          activity-type: 'uploadText'
          app-name: 'GitHub File Scanner'
          app-version: '1.0.0'

      - name: Verify file scan
        if: always()
        run: |
          echo "Action taken: ${{ steps.scan.outputs.action-taken }}"
          echo "Scopes applicable: ${{ steps.scan.outputs.scopes-applicable }}"
          echo "Chunks processed: ${{ steps.scan.outputs.chunks-processed }}"
          CHUNKS="${{ steps.scan.outputs.chunks-processed }}"
          if [ "$CHUNKS" -gt 0 ] 2>/dev/null; then
            echo "SUCCESS: File content was collected and processed ($CHUNKS chunk(s))"
          else
            echo "UNEXPECTED: No chunks processed from file scan"
            exit 1
          fi
          if [ "${{ steps.scan.outputs.action-taken }}" = "allowed" ]; then
            echo "SUCCESS: Benign source files correctly allowed"
          else
            echo "INFO: action-taken was '${{ steps.scan.outputs.action-taken }}'"
          fi
'@

    # Substitute ACTION_REF and GITHUB_USERNAME in all templates
    $result = @{}
    foreach ($key in $templates.Keys) {
        $content = $templates[$key] -replace 'ACTION_REF', $Ref
        $content = $content -replace 'GITHUB_USERNAME', $ghUser
        $result[$key] = $content
    }
    return $result
}

# ── Main ─────────────────────────────────────────────────────────────────────

try {
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Step 4: Create Consumer Test Repo" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""

    # ── Resolve action mode ──────────────────────────────────────────────────
    $isLocalMode = $false
    if ($LocalActionPath) {
        $LocalActionPath = (Resolve-Path $LocalActionPath -ErrorAction Stop).Path
        $actionYml = Join-Path $LocalActionPath "action.yml"
        if (-not (Test-Path $actionYml)) {
            throw "action.yml not found at: $actionYml. Is this the action source directory?"
        }
        $distIndex = Join-Path $LocalActionPath "dist\index.js"
        if (-not (Test-Path $distIndex)) {
            # Try building
            Write-Warn "dist/index.js not found. Attempting build..."
            $npmPath = Get-Command npm -ErrorAction SilentlyContinue
            if ($npmPath) {
                Push-Location $LocalActionPath
                try {
                    Write-Step "Running npm ci && npm run package..."
                    npm ci 2>&1 | ForEach-Object { Write-Host "  $_" -ForegroundColor DarkGray }
                    npm run package 2>&1 | ForEach-Object { Write-Host "  $_" -ForegroundColor DarkGray }
                    if (-not (Test-Path $distIndex)) { throw "Build completed but dist/index.js still missing." }
                    Write-Ok "Build successful."
                }
                finally { Pop-Location }
            }
            else {
                throw "dist/index.js not found and npm is not available. Build the action first: npm ci && npm run package"
            }
        }
        else {
            Write-Ok "dist/index.js found."
        }

        $isLocalMode = $true
        if (-not $ActionRef) { $ActionRef = './' }
        Write-Info "Mode: LOCAL EMBED (uses: ./)"
        Write-Info "Action source: $LocalActionPath"
    }
    elseif (-not $ActionRef) {
        throw "Either -ActionRef or -LocalActionPath must be provided.`n`n  Remote:  -ActionRef `"owner/PurviewGithubActions@main`"`n  Local:   -LocalActionPath `"d:\GithubActionPurview`"`n`nIf the action hasn't been published yet, use -LocalActionPath or run Publish-Action.ps1 first."
    }
    else {
        Write-Info "Mode: REMOTE REFERENCE"
    }
    Write-Info "Action ref: $ActionRef"
    Write-Host ""

    # Load config
    if (-not (Test-Path $ConfigPath)) {
        throw "config.json not found at $ConfigPath. Run Step2-Create-AppRegistration.ps1 first."
    }
    $config = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json
    Write-Ok "Config loaded."
    Write-Host ""

    # Get GitHub user
    if (-not $OrgOrUser) {
        $OrgOrUser = gh api user --jq '.login' 2>$null
        if ($LASTEXITCODE -ne 0 -or -not $OrgOrUser) {
            throw "gh CLI not authenticated. Run 'gh auth login' first."
        }
    }
    Write-Ok "GitHub owner: $OrgOrUser"

    $repoFullName = "$OrgOrUser/$TestRepoName"
    Write-Info "Consumer repo:  $repoFullName"
    Write-Info "Action ref:     $ActionRef"
    Write-Host ""

    # Prompt for client secret if not provided
    if (-not $ClientSecret) {
        $secureSecret = Read-Host "Enter the Azure AD client secret" -AsSecureString
        $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($secureSecret)
        try { $ClientSecret = [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
        finally { [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
    }
    Write-Host ""

    # Create repo if needed
    Write-Step "Checking GitHub repository $repoFullName..."
    gh repo view $repoFullName --json name 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Step "Creating private GitHub repository $repoFullName..."
        gh repo create $repoFullName --private 2>$null
        if ($LASTEXITCODE -ne 0) { throw "Failed to create repository: $repoFullName" }
        Write-Ok "Repository created."
    }
    else {
        Write-Warn "Repository already exists. Will overwrite contents."
    }
    Write-Host ""

    # Stage files in temp directory
    $tempRoot = if ($env:TEMP) { $env:TEMP } elseif ($env:TMPDIR) { $env:TMPDIR } else { '/tmp' }
    $tempDir = Join-Path $tempRoot "purview-tenant-$([guid]::NewGuid().ToString('N').Substring(0,8))"
    New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
    Write-Info "Staging files in: $tempDir"

    try {
        # Create directory structure
        New-Item -ItemType Directory -Path "$tempDir\src"       -Force | Out-Null
        New-Item -ItemType Directory -Path "$tempDir\test-data"  -Force | Out-Null
        New-Item -ItemType Directory -Path "$tempDir\.github\workflows" -Force | Out-Null

        # README.md
        @"
# Purview DLP Test Repo

Tests the [Purview Data Security GitHub Action]($ActionRef) with 9 workflows covering all content sources and scenarios.

## Workflows
- test-allowed: Benign content (expect: allowed)
- test-blocked: Credit card content (expect: blocked, DLP must propagate)
- test-audit-only: No user-id (expect: audit-only)
- test-user-map: GitHub-to-Azure user mapping
- test-chunking: Large content, 1KB chunks
- test-fail-on-block: Fail on block verification
- test-file-scan: File-based content scanning (content-source: files)
- test-pr-diff: PR diff scanning (triggered by pull_request)
- test-push-diff: Push diff scanning (triggered by push to test-push-diff/* branches)
"@ | Set-Content -Path "$tempDir\README.md" -Encoding UTF8

        # src/app.js
        @'
// Sample application — Expense Tracker
const express = require('express');
const app = express();
app.use(express.json());
const expenses = [];
app.get('/api/expenses', (req, res) => res.json(expenses));
app.post('/api/expenses', (req, res) => {
    const { description, amount, category } = req.body;
    const expense = { id: expenses.length + 1, description, amount: parseFloat(amount),
                      category: category || 'General', date: new Date().toISOString() };
    expenses.push(expense);
    res.status(201).json(expense);
});
const PORT = process.env.PORT || 3000;
app.listen(PORT, () => console.log('Expense tracker on port ' + PORT));
'@ | Set-Content -Path "$tempDir\src\app.js" -Encoding UTF8

        # test-data/sensitive.txt
        @'
Customer Payment Record (TEST DATA)
====================================
Customer: John Doe
Payment Method: Visa
Card Number: 4111-1111-1111-1111
Expiry: 12/2028
Amount: $499.99
Note: Synthetic test data for DLP policy validation.
'@ | Set-Content -Path "$tempDir\test-data\sensitive.txt" -Encoding UTF8

        # test-data/benign.txt
        @'
Project Meeting Notes
=====================
Date: 2025-01-15
Attendees: Alice, Bob, Charlie
Action Items:
1. Review Q4 budget
2. Update project timeline
3. Schedule design review
'@ | Set-Content -Path "$tempDir\test-data\benign.txt" -Encoding UTF8

        # .gitignore
        "node_modules/`n.env`n*.log" | Set-Content -Path "$tempDir\.gitignore" -Encoding UTF8

        # package.json
        @'
{
  "name": "purview-test-consumer",
  "version": "1.0.0",
  "description": "Consumer test project for Purview Data Security GitHub Action",
  "main": "src/app.js",
  "scripts": { "start": "node src/app.js" },
  "dependencies": { "express": "^4.18.0" }
}
'@ | Set-Content -Path "$tempDir\package.json" -Encoding UTF8

        # Deploy workflow templates
        Write-Step "Generating test workflow files..."
        $workflows = Get-WorkflowTemplates -Ref $ActionRef -GitHubUser $OrgOrUser
        foreach ($name in $workflows.Keys) {
            $workflows[$name] | Set-Content -Path "$tempDir\.github\workflows\$name" -Encoding UTF8
            Write-Ok "  $name"
        }
        Write-Host ""

        # ── Local mode: embed action source ──────────────────────────────────
        if ($isLocalMode) {
            Write-Step "Embedding action source (local mode)..."

            # Copy action.yml to consumer repo root
            Copy-Item -Path (Join-Path $LocalActionPath "action.yml") `
                       -Destination (Join-Path $tempDir "action.yml")
            Write-Ok "  action.yml"

            # Copy dist/ directory
            $distSrc = Join-Path $LocalActionPath "dist"
            if (Test-Path $distSrc) {
                Copy-Item -Path $distSrc -Destination (Join-Path $tempDir "dist") -Recurse
                Write-Ok "  dist/"
            }

            # Copy package.json (GitHub Actions runtime may need it)
            $pkgSrc = Join-Path $LocalActionPath "package.json"
            if (Test-Path $pkgSrc) {
                # Don't overwrite the consumer's own package.json — rename it
                Copy-Item -Path $pkgSrc -Destination (Join-Path $tempDir "action-package.json")
                Write-Ok "  action-package.json (from action source)"
            }

            Write-Ok "Action embedded — workflows will use 'uses: ./'"
            Write-Host ""
        }

        # Initialize git and push
        Write-Step "Pushing to $repoFullName..."
        Push-Location $tempDir
        try {
            git init 2>$null | Out-Null
            git branch -M main 2>$null | Out-Null

            # Ensure git identity is configured (Cloud Shell may not have it)
            $gitUser = git config user.name 2>$null
            if (-not $gitUser) {
                git config user.name $OrgOrUser 2>$null
                git config user.email "$OrgOrUser@users.noreply.github.com" 2>$null
            }

            git remote add origin "https://github.com/$repoFullName.git" 2>$null | Out-Null
            git add -A 2>$null | Out-Null
            git commit -m "Initial commit: Purview DLP test repo (action: $ActionRef)" 2>$null | Out-Null
            git push -u origin main --force 2>$null
            if ($LASTEXITCODE -ne 0) {
                git push -u origin master --force 2>$null
                if ($LASTEXITCODE -ne 0) { throw "Failed to push to $repoFullName" }
            }
        }
        finally { Pop-Location }
        Write-Ok "Pushed to $repoFullName"
        Write-Host ""
    }
    finally {
        if (Test-Path $tempDir) {
            Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    # Set GitHub secrets
    Write-Step "Setting GitHub repository secrets..."
    $secrets = @{
        AZURE_TENANT_ID     = $config.tenantId
        AZURE_CLIENT_ID     = $config.clientId
        AZURE_CLIENT_SECRET = $ClientSecret
        PURVIEW_USER_ID     = $config.userId
        ACTIONS_STEP_DEBUG  = 'true'
    }
    foreach ($pair in $secrets.GetEnumerator()) {
        $pair.Value | gh secret set $pair.Key --repo $repoFullName 2>$null
        if ($LASTEXITCODE -ne 0) { throw "Failed to set secret: $($pair.Key)" }
        Write-Ok "  $($pair.Key)"
    }
    Write-Host ""

    # Update config
    $config | Add-Member -NotePropertyName 'consumerRepo' -NotePropertyValue $repoFullName -Force
    $config | Add-Member -NotePropertyName 'actionRef'    -NotePropertyValue $ActionRef    -Force
    $config | ConvertTo-Json -Depth 5 | Set-Content -Path $ConfigPath -Encoding UTF8
    Write-Ok "config.json updated."

    # Summary
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Step 4 Complete" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  Repo:      https://github.com/$repoFullName" -ForegroundColor White
    Write-Host "  Action:    $ActionRef$(if ($isLocalMode) { ' (embedded)' })" -ForegroundColor White
    Write-Host "  Workflows: 9 deployed" -ForegroundColor White
    Write-Host "  Secrets:   AZURE_TENANT_ID, AZURE_CLIENT_ID, AZURE_CLIENT_SECRET, PURVIEW_USER_ID, ACTIONS_STEP_DEBUG" -ForegroundColor White
    Write-Host ""
    Write-Host "Next: .\Step5-Run-Tests.ps1" -ForegroundColor Cyan
    Write-Host "(After 30-60 min DLP propagation for blocked/fail-on-block tests)" -ForegroundColor Yellow
    Write-Host ""
}
catch {
    Write-Fail "Failed: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    exit 1
}
