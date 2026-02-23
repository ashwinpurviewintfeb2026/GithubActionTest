<#
.SYNOPSIS
    Creates a consumer test repository that uses the Purview GitHub Action.

.DESCRIPTION
    Simulates a real customer project that USES the action from a separate product repo.
    Creates a private GitHub repo, populates it with sample project files and test data,
    deploys 7 test workflow YAML files, and sets the required GitHub secrets.

    The action repo (PurviewGithubActions) must already exist. Use Setup-ActionRepo.ps1
    to publish it first if needed.

.PARAMETER TestRepoName
    Name for the consumer test repository.

.PARAMETER ActionRepoName
    Name of the product repo that holds the action code. Defaults to PurviewGithubActions.

.PARAMETER ActionRef
    Git ref (branch/tag) for the action. Defaults to main.

.PARAMETER OrgOrUser
    GitHub organization or username. Defaults to the authenticated user.

.PARAMETER ClientSecret
    The Azure AD client secret. If omitted, you will be prompted securely.

.EXAMPLE
    .\Setup-GitHub.ps1 -TestRepoName "purview-consumer-test" -ClientSecret "abc123"
    .\Setup-GitHub.ps1 -TestRepoName "purview-consumer-test"
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$TestRepoName,

    [Parameter()]
    [string]$ActionRepoName = "PurviewGithubActions",

    [Parameter()]
    [string]$ActionRef = "main",

    [Parameter()]
    [string]$OrgOrUser,

    [Parameter()]
    [string]$ClientSecret,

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

function New-ConsumerRepoFiles {
    param([string]$TempDir)

    Write-Step "Creating sample project files for consumer repo..."

    # README.md
    @"
# Sample Consumer Project

This is a simulated customer repository that uses the **Purview Data Security GitHub Action**
to scan code for sensitive content before it reaches the repository.

## Structure

- ``src/`` - Sample application source code
- ``test-data/`` - Test data files (some contain sensitive content for testing)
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
Amount: $499.99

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
        [string]$ActionRef,
        [string]$GitHubUsername
    )
    Write-Step "Deploying test workflows..."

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
        $content = $content -replace 'ACTION_REF', $ActionRef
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
        git commit -m "Initial commit: sample consumer project with Purview test workflows" 2>$null | Out-Null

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
        [string]$ActionRepoFullName,
        [string]$ConsumerRepoFullName
    )
    $config = Get-Content -Path $Path -Raw | ConvertFrom-Json
    if ($config.PSObject.Properties['githubRepo']) {
        $config.PSObject.Properties.Remove('githubRepo')
    }
    $config | Add-Member -NotePropertyName 'actionRepo' -NotePropertyValue $ActionRepoFullName -Force
    $config | Add-Member -NotePropertyName 'consumerRepo' -NotePropertyValue $ConsumerRepoFullName -Force
    $config | ConvertTo-Json -Depth 5 | Set-Content -Path $Path -Encoding UTF8
    Write-Ok "Config updated: actionRepo=$ActionRepoFullName, consumerRepo=$ConsumerRepoFullName"
}

# --- Main ---

try {
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Consumer Test Repo Setup" -ForegroundColor Cyan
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

    $actionRepoFullName = "$OrgOrUser/$ActionRepoName"
    $consumerRepoFullName = "$OrgOrUser/$TestRepoName"

    Write-Host ""
    Write-Info "Action repo (reference): $actionRepoFullName"
    Write-Info "Consumer test repo:      $consumerRepoFullName"
    Write-Host ""

    # 3. Verify action repo exists
    if (-not (Test-RepoExists -RepoFullName $actionRepoFullName)) {
        Write-Warn "Action repo $actionRepoFullName does not exist."
        Write-Warn "Run Setup-ActionRepo.ps1 first to publish the action, or workflows will fail."
        Write-Host ""
    }
    else {
        Write-Ok "Action repo exists: $actionRepoFullName"
    }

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

    # 6. Prepare temp directory for consumer repo contents
    $tempDir = Join-Path $env:TEMP "purview-consumer-$([guid]::NewGuid().ToString('N').Substring(0,8))"
    New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
    Write-Info "Staging consumer repo in: $tempDir"

    try {
        # Determine action reference for workflows
        $actionRef = "$actionRepoFullName@$ActionRef"
        Write-Info "Workflows will use action ref: $actionRef"
        Write-Host ""

        # Create sample project files
        New-ConsumerRepoFiles -TempDir $tempDir
        Write-Host ""

        # Deploy test workflows
        Deploy-TestWorkflows -TempDir $tempDir -ActionRef $actionRef -GitHubUsername $OrgOrUser
        Write-Host ""

        # Initialize git and push
        Initialize-ConsumerRepo -TempDir $tempDir -ConsumerRepoFullName $consumerRepoFullName
        Write-Host ""

        # Set secrets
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

    # 7. Update config
    Update-Config -Path $ConfigPath -ActionRepoFullName $actionRepoFullName -ConsumerRepoFullName $consumerRepoFullName

    # Summary
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Consumer Repo Setup Complete" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  Consumer repo:  https://github.com/$consumerRepoFullName" -ForegroundColor White
    Write-Host "  Action ref:     $actionRef" -ForegroundColor White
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
