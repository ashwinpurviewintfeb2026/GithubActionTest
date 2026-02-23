<#
.SYNOPSIS
    Shared helper functions for tenant-setup scripts.

.DESCRIPTION
    Dot-source this file to get common write/log functions and config
    validation utilities.

    Usage:  . "$PSScriptRoot\Helpers.ps1"
#>

# ── Console helpers ──────────────────────────────────────────────────────────

function Write-Step  { param([string]$Message) Write-Host "[STEP] $Message" -ForegroundColor Cyan }
function Write-Ok    { param([string]$Message) Write-Host "[OK]   $Message" -ForegroundColor Green }
function Write-Warn  { param([string]$Message) Write-Host "[WARN] $Message" -ForegroundColor Yellow }
function Write-Fail  { param([string]$Message) Write-Host "[FAIL] $Message" -ForegroundColor Red }
function Write-Info  { param([string]$Message) Write-Host "[INFO] $Message" -ForegroundColor White }

# ── Config validation ────────────────────────────────────────────────────────

$script:GuidRegex = '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'

function Test-ConfigJson {
    <#
    .SYNOPSIS
        Validates config.json exists and contains required fields.
    .PARAMETER ConfigPath
        Path to config.json.
    .PARAMETER RequiredFields
        Array of field names that must be non-empty. Defaults to tenantId + clientId.
    .OUTPUTS
        The parsed config object, or throws on failure.
    #>
    param(
        [Parameter(Mandatory)]
        [string]$ConfigPath,

        [Parameter()]
        [string[]]$RequiredFields = @('tenantId', 'clientId')
    )

    if (-not (Test-Path $ConfigPath)) {
        throw "config.json not found at $ConfigPath. Run Step2-Create-AppRegistration.ps1 first."
    }

    $config = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json

    foreach ($field in $RequiredFields) {
        $val = $config.$field
        if (-not $val -or ($val -is [string] -and [string]::IsNullOrWhiteSpace($val))) {
            throw "config.json is missing required field '$field'. Re-run the step that populates it."
        }
    }

    # Validate GUIDs where expected
    $guidFields = @('tenantId', 'clientId', 'userId')
    foreach ($field in $guidFields) {
        $val = $config.$field
        if ($val -and $val -is [string] -and -not [string]::IsNullOrWhiteSpace($val)) {
            if ($val -notmatch $script:GuidRegex) {
                throw "config.json field '$field' is not a valid GUID: $val"
            }
        }
    }

    return $config
}

function Test-GhCli {
    <#
    .SYNOPSIS
        Verifies gh CLI is authenticated.
    #>
    $user = gh api user --jq '.login' 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $user) {
        throw "gh CLI not authenticated. Run 'gh auth login' first."
    }
    return $user
}

function Test-AzCli {
    <#
    .SYNOPSIS
        Verifies az CLI is authenticated and returns account info.
    #>
    $account = az account show --output json 2>$null | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0 -or -not $account) {
        throw "az CLI not authenticated. Run 'az login' first."
    }
    return $account
}
