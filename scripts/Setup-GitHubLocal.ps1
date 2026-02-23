<#
.SYNOPSIS
    Creates a consumer test repository with the action code embedded locally.

.DESCRIPTION
    Alternative to Setup-ActionRepo.ps1 + Setup-GitHub.ps1. Instead of publishing
    the action to a separate public repo, this script embeds the built action
    (action.yml + dist/) directly into the consumer test repo. Workflows use
    "uses: ./" to reference the action locally.

    This lets you test the action in GitHub Actions without checking the action
    code into a separate public repository.

    Steps:
      1. Builds the action code locally (npm run all) if not already built.
      2. Creates a private GitHub repo for the consumer test project.
      3. Copies action.yml + dist/ into the repo (for local action reference).
      4. Populates sample project files and test data.
      5. Deploys 7 test workflow YAML files (using "uses: ./").
      6. Sets the required GitHub secrets.

.PARAMETER TestRepoName
    Name for the consumer test repository.

.PARAMETER OrgOrUser
    GitHub organization or username. Defaults to the authenticated user.

.PARAMETER ClientSecret
    The Azure AD client secret. If omitted, you will be prompted securely.

.PARAMETER ActionSourcePath
    Path to the local action source code. Defaults to the parent of the scripts directory.

.PARAMETER ConfigPath
    Path to config.json.

.EXAMPLE
    .\Setup-GitHubLocal.ps1 -TestRepoName "purview-local-test" -ClientSecret "abc123"
    .\Setup-GitHubLocal.ps1 -TestRepoName "purview-local-test"
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$TestRepoName,

    [Parameter()]
    [string]$OrgOrUser,

    [Parameter()]
    [string]$ClientSecret,

    [Parameter()]
    [string]$ActionSourcePath = (Split-Path $PSScriptRoot -Parent),

    [Parameter()]
    [string]$ConfigPath = "$PSScriptRoot\config.json"
)

$ErrorActionPreference = 'Stop'

# --- Logging helpers ---
function Write-Step  { param([string]$Message) Write-Host "[STEP] $Message" -ForegroundColor Cyan }
function Write-Ok    { param([string]$Message) Write-Host "[OK]   $Message" -ForegroundColor Green }
function Write-Warn  { param([string]$Message) Write-Host "[WARN] $Message" -ForegroundColor Yellow }
function Write-Fail  { param([string]$Message) Write-Host "[FAIL] $Message" -ForegroundColor Red }
function Write-Info  { param([string]$Message) Write-Host "[INFO] $Message" -ForegroundColor White }

# --- Functions ---

function Get-AuthenticatedUser {
    $user = gh api user --jq '.login' 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $user) {
        throw "gh CLI not authenticated. Run 'gh auth login' first."
    }
    return $user
}

function Test-RepoExists {
    param([string]$RepoFullName)
    gh repo view $RepoFullName --json name 2>$null | Out-Null
    return $LASTEXITCODE -eq 0
}

function Build-ActionCode {
    param([string]$SourcePath)
    Write-Step "Checking action build..."
    if (-not (Test-Path "$SourcePath\dist\index.js")) {
        Write-Info "dist/index.js not found. Running 'npm run all'..."
        Push-Location $SourcePath
        try {
            npm run all 2>&1 | Out-Null
            if ($LASTEXITCODE -ne 0) {
                Write-Warn "npm run all had issues. Trying individual steps..."
                npm run build 2>&1 | Out-Null
                npm run package 2>&1 | Out-Null
            }
        }
        finally {
            Pop-Location
        }
    }
    if (-not (Test-Path "$SourcePath\dist\index.js")) {
        throw "Action build failed: dist/index.js not found at $SourcePath\dist\index.js"
    }
    Write-Ok "Action code is built."
}

function Copy-ActionToConsumer {
    param([string]$SourcePath, [string]$TempDir)
    Write-Step "Embedding action code into consumer repo..."

    # Copy action.yml
    $actionYml = Join-Path $SourcePath "action.yml"
    if (-not (Test-Path $actionYml)) {
        throw "action.yml not found at $actionYml"
    }
    Copy-Item -Path $actionYml -Destination "$TempDir\action.yml" -Force

    # Copy dist/ directory
    $distDir = Join-Path $SourcePath "dist"
    if (-not (Test-Path $distDir)) {
        throw "dist/ directory not found at $distDir"
    }
    Copy-Item -Path $distDir -Destination "$TempDir\dist" -Recurse -Force

    Write-Ok "Copied action.yml and dist/ into consumer repo."
}

function New-ConsumerRepoFiles {
    param([string]$TempDir)

    Write-Step "Creating sample project files for consumer repo..."

    # README.md
    @"
# Sample Consumer Project (Local Action)

This is a simulated customer repository that uses the **Purview Data Security GitHub Action**
to scan code for sensitive content before it reaches the repository.

The action code is embedded directly in this repo (action.yml + dist/) and workflows
reference it via ``uses: ./``.

## Structure

- ``src/`` - Sample application source code
- ``test-data/`` - Test data files (some contain sensitive content for testing)
- ``dist/`` - Compiled action code (embedded)
- ``action.yml`` - Action metadata (embedded)
- ``.github/workflows/`` - GitHub Actions workflows that use the Purview action

## Workflows

The test workflows exercise different scenarios of the Purview DLP scan action:

| Workflow | Description |
|----------|-------------|
| test-allowed | Benign content scan (expect: allowed) |
| test-blocked | Credit card content (expect: blocked) |
| test-audit-only | No user ID (expect: audit-only) |
| test-pr-diff | PR diff scanning |
| test-user-map | GitHub-to-Azure user mapping |
| test-chunking | Large content with small chunk size |
| test-fail-on-block | Fail on block behavior verification |
"@ | Set-Content -Path "$TempDir\README.md" -Encoding UTF8

    # src/app.js - benign application code
    New-Item -ItemType Directory -Path "$TempDir\src" -Force | Out-Null
    @"
// Sample application - Expense Tracker
const express = require('express');
const app = express();

app.use(express.json());

const expenses = [];

app.get('/api/expenses', (req, res) => {
    res.json(expenses);
});

app.post('/api/expenses', (req, res) => {
    const { description, amount, category } = req.body;
    const expense = {
        id: expenses.length + 1,
        description,
        amount: parseFloat(amount),
        category: category || 'General',
        date: new Date().toISOString()
    };
    expenses.push(expense);
    res.status(201).json(expense);
});

app.get('/api/expenses/summary', (req, res) => {
    const total = expenses.reduce((sum, e) => sum + e.amount, 0);
    const byCategory = expenses.reduce((acc, e) => {
        acc[e.category] = (acc[e.category] || 0) + e.amount;
        return acc;
    }, {});
    res.json({ total, byCategory, count: expenses.length });
});

const PORT = process.env.PORT || 3000;
app.listen(PORT, () => console.log('Expense tracker running on port ' + PORT));
"@ | Set-Content -Path "$TempDir\src\app.js" -Encoding UTF8

    # src/config.json - sample config (benign)
    @"
{
    "appName": "Expense Tracker",
    "version": "1.0.0",
    "database": {
        "host": "localhost",
        "port": 5432,
        "name": "expenses_db"
    },
    "features": {
        "enableNotifications": true,
        "maxExpenseAmount": 10000,
        "currencies": ["USD", "EUR", "GBP"]
    }
}
"@ | Set-Content -Path "$TempDir\src\config.json" -Encoding UTF8

    # test-data/sensitive.txt - contains test credit card number (for PR diff test)
    New-Item -ItemType Directory -Path "$TempDir\test-data" -Force | Out-Null
    @"
Customer Payment Record (TEST DATA)
====================================
Customer: John Doe
Email: john.doe@example.com
Payment Method: Visa
Card Number: 4111-1111-1111-1111
Expiry: 12/2028
Amount: `$499.99

Note: This file contains synthetic test data for DLP policy validation.
"@ | Set-Content -Path "$TempDir\test-data\sensitive.txt" -Encoding UTF8

    # test-data/benign.txt - safe content
    @"
Project Meeting Notes
=====================
Date: 2025-01-15
Attendees: Alice, Bob, Charlie

Action Items:
1. Review Q4 budget proposal
2. Update project timeline
3. Schedule design review for next sprint
4. Prepare customer demo environment

Next meeting: 2025-01-22
"@ | Set-Content -Path "$TempDir\test-data\benign.txt" -Encoding UTF8

    # .gitignore
    @"
node_modules/
.env
*.log
"@ | Set-Content -Path "$TempDir\.gitignore" -Encoding UTF8

    # package.json - simple consumer project
    @"
{
    "name": "sample-consumer-project",
    "version": "1.0.0",
    "description": "Sample project for testing Purview Data Security GitHub Action",
    "main": "src/app.js",
    "scripts": {
        "start": "node src/app.js"
    },
    "dependencies": {
        "express": "^4.18.0"
    }
}
"@ | Set-Content -Path "$TempDir\package.json" -Encoding UTF8

    Write-Ok "Sample project files created."
}

function Deploy-TestWorkflows {
    param(
        [string]$TempDir,
        [string]$GitHubUsername
    )
    Write-Step "Deploying test workflows (local action reference)..."

    # Locate test workflow templates
    $templateDir = Join-Path (Split-Path $PSScriptRoot -Parent) "test-workflows"
    if (-not (Test-Path $templateDir)) {
        $templateDir = Join-Path $PSScriptRoot ".." "test-workflows"
    }
    if (-not (Test-Path $templateDir)) {
        throw "test-workflows directory not found. Expected at: $(Join-Path (Split-Path $PSScriptRoot -Parent) 'test-workflows')"
    }

    $workflowDir = Join-Path $TempDir ".github" "workflows"
    New-Item -ItemType Directory -Path $workflowDir -Force | Out-Null

    $templateFiles = Get-ChildItem -Path $templateDir -Filter "test-*.yml" -ErrorAction SilentlyContinue
    if (-not $templateFiles -or $templateFiles.Count -eq 0) {
        throw "No test workflow templates found in $templateDir."
    }

    foreach ($file in $templateFiles) {
        $content = Get-Content -Path $file.FullName -Raw
        # Key difference: use local action reference instead of remote repo
        $content = $content -replace 'ACTION_REF', './'
        $content = $content -replace 'GITHUB_USERNAME', $GitHubUsername
        $destPath = Join-Path $workflowDir $file.Name
        Set-Content -Path $destPath -Value $content -Encoding UTF8
        Write-Ok "  Created: .github/workflows/$($file.Name)"
    }
}

function Set-GitHubSecret {
    param([string]$Repo, [string]$Name, [string]$Value)
    $Value | gh secret set $Name --repo $Repo 2>$null
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to set secret: $Name"
    }
}

function Set-AllSecrets {
    param(
        [string]$Repo,
        [hashtable]$Config,
        [string]$Secret
    )
    Write-Step "Setting GitHub repository secrets on $Repo..."

    $secrets = @{
        'AZURE_TENANT_ID'      = $Config.tenantId
        'AZURE_CLIENT_ID'      = $Config.clientId
        'AZURE_CLIENT_SECRET'  = $Secret
        'PURVIEW_USER_ID'      = $Config.userId
        'ACTIONS_STEP_DEBUG'   = 'true'
    }

    foreach ($pair in $secrets.GetEnumerator()) {
        Set-GitHubSecret -Repo $Repo -Name $pair.Key -Value $pair.Value
        Write-Ok "  Secret set: $($pair.Key)"
    }
}

function Initialize-ConsumerRepo {
    param([string]$TempDir, [string]$ConsumerRepoFullName)
    Write-Step "Initializing and pushing consumer repo..."

    Push-Location $TempDir
    try {
        git init 2>$null | Out-Null
        git branch -M main 2>$null | Out-Null

        $remoteUrl = "https://github.com/$ConsumerRepoFullName.git"
        git remote add origin $remoteUrl 2>$null | Out-Null

        git add -A 2>$null | Out-Null
        git commit -m "Initial commit: sample project with embedded Purview action and test workflows" 2>$null | Out-Null

        git push -u origin main --force 2>$null
        if ($LASTEXITCODE -ne 0) {
            git push -u origin master --force 2>$null
            if ($LASTEXITCODE -ne 0) {
                throw "Failed to push consumer repo to $ConsumerRepoFullName."
            }
        }
        Write-Ok "Consumer repo pushed to $ConsumerRepoFullName"
    }
    finally {
        Pop-Location
    }
}

function Update-Config {
    param(
        [string]$Path,
        [string]$ConsumerRepoFullName
    )
    if (-not (Test-Path $Path)) {
        Write-Warn "Config file not found at $Path. Skipping config update."
        return
    }
    $config = Get-Content -Path $Path -Raw | ConvertFrom-Json
    if ($config.PSObject.Properties['githubRepo']) {
        $config.PSObject.Properties.Remove('githubRepo')
    }
    $config | Add-Member -NotePropertyName 'actionRepo' -NotePropertyValue 'local' -Force
    $config | Add-Member -NotePropertyName 'consumerRepo' -NotePropertyValue $ConsumerRepoFullName -Force
    $config | ConvertTo-Json -Depth 5 | Set-Content -Path $Path -Encoding UTF8
    Write-Ok "Config updated: actionRepo=local, consumerRepo=$ConsumerRepoFullName"
}

# --- Main ---

try {
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Consumer Test Repo Setup (Local Action)" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""

    # 1. Load config
    if (-not (Test-Path $ConfigPath)) {
        throw "Config file not found at $ConfigPath. Run Setup-AzureApp.ps1 first."
    }
    $config = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json
    $configHash = @{
        tenantId  = $config.tenantId
        clientId  = $config.clientId
        userId    = $config.userId
    }
    Write-Ok "Config loaded from $ConfigPath"

    # 2. Get GitHub user
    if (-not $OrgOrUser) {
        $OrgOrUser = Get-AuthenticatedUser
    }
    Write-Ok "GitHub owner: $OrgOrUser"

    $consumerRepoFullName = "$OrgOrUser/$TestRepoName"

    Write-Host ""
    Write-Info "Consumer test repo: $consumerRepoFullName"
    Write-Info "Action source:      $ActionSourcePath"
    Write-Info "Action reference:   ./ (embedded locally)"
    Write-Host ""

    # 3. Build action code if needed
    Build-ActionCode -SourcePath $ActionSourcePath
    Write-Host ""

    # 4. Prompt for client secret if not provided
    if (-not $ClientSecret) {
        Write-Host ""
        $secureSecret = Read-Host "Enter the Azure AD client secret" -AsSecureString
        $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($secureSecret)
        try {
            $ClientSecret = [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
        }
        finally {
            [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
        }
    }
    Write-Host ""

    # 5. Create consumer repo if needed
    if (Test-RepoExists -RepoFullName $consumerRepoFullName) {
        Write-Warn "Consumer repo $consumerRepoFullName already exists. Will overwrite contents."
    }
    else {
        Write-Step "Creating private GitHub repository: $consumerRepoFullName..."
        gh repo create $consumerRepoFullName --private 2>$null
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to create repository: $consumerRepoFullName"
        }
        Write-Ok "Repository created: $consumerRepoFullName"
    }
    Write-Host ""

    # 6. Prepare temp directory
    $tempDir = Join-Path $env:TEMP "purview-local-$([guid]::NewGuid().ToString('N').Substring(0,8))"
    New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
    Write-Info "Staging consumer repo in: $tempDir"

    try {
        # 7. Embed action code
        Copy-ActionToConsumer -SourcePath $ActionSourcePath -TempDir $tempDir
        Write-Host ""

        # 8. Create sample project files
        New-ConsumerRepoFiles -TempDir $tempDir
        Write-Host ""

        # 9. Deploy test workflows with local action reference
        Deploy-TestWorkflows -TempDir $tempDir -GitHubUsername $OrgOrUser
        Write-Host ""

        # 10. Initialize git and push
        Initialize-ConsumerRepo -TempDir $tempDir -ConsumerRepoFullName $consumerRepoFullName
        Write-Host ""

        # 11. Set secrets
        Set-AllSecrets -Repo $consumerRepoFullName -Config $configHash -Secret $ClientSecret
        Write-Host ""
    }
    finally {
        # Clean up temp directory
        if (Test-Path $tempDir) {
            Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            Write-Info "Temp directory cleaned up."
        }
    }

    # 12. Update config
    Update-Config -Path $ConfigPath -ConsumerRepoFullName $consumerRepoFullName

    # Summary
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Consumer Repo Setup Complete (Local)" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  Consumer repo:  https://github.com/$consumerRepoFullName" -ForegroundColor White
    Write-Host "  Action ref:     ./ (embedded in repo)" -ForegroundColor White
    Write-Host "  Secrets set:    AZURE_TENANT_ID, AZURE_CLIENT_ID, AZURE_CLIENT_SECRET, PURVIEW_USER_ID, ACTIONS_STEP_DEBUG" -ForegroundColor White
    Write-Host "  Workflows:      7 test workflows deployed" -ForegroundColor White
    Write-Host ""
    Write-Host "Next steps:" -ForegroundColor Cyan
    Write-Host "  1. Run .\Setup-DLPPolicy.ps1 to create a DLP policy (if not already done)" -ForegroundColor White
    Write-Host "  2. Wait 30-60 minutes for DLP policy propagation" -ForegroundColor White
    Write-Host "  3. Run .\Run-Tests.ps1 to trigger and monitor test workflows" -ForegroundColor White
    Write-Host ""
}
catch {
    Write-Fail "Setup failed: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    exit 1
}
