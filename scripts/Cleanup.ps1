<#
.SYNOPSIS
    Cleans up all test resources created by the setup scripts.

.DESCRIPTION
    Removes: client secrets, app registration (optional), GitHub secrets,
    GitHub repository (optional), and provides DLP policy cleanup guidance.

.PARAMETER DeleteApp
    Delete the entire Azure AD app registration (not just secrets).

.PARAMETER DeleteRepo
    Delete the GitHub repository.

.PARAMETER DeletePolicy
    Show guidance for deleting the DLP policy.

.PARAMETER Force
    Skip confirmation prompts.

.EXAMPLE
    .\Cleanup.ps1
    .\Cleanup.ps1 -DeleteApp -DeleteRepo -DeletePolicy -Force
#>
[CmdletBinding()]
param(
    [Parameter()]
    [string]$ConfigPath = "$PSScriptRoot\config.json",

    [Parameter()]
    [switch]$DeleteApp,

    [Parameter()]
    [switch]$DeleteRepo,

    [Parameter()]
    [switch]$DeletePolicy,

    [Parameter()]
    [switch]$Force
)

$ErrorActionPreference = 'Stop'

# --- Logging helpers ---
function Write-Step  { param([string]$Message) Write-Host "[STEP] $Message" -ForegroundColor Cyan }
function Write-Ok    { param([string]$Message) Write-Host "[OK]   $Message" -ForegroundColor Green }
function Write-Warn  { param([string]$Message) Write-Host "[WARN] $Message" -ForegroundColor Yellow }
function Write-Fail  { param([string]$Message) Write-Host "[FAIL] $Message" -ForegroundColor Red }
function Write-Info  { param([string]$Message) Write-Host "[INFO] $Message" -ForegroundColor White }

function Confirm-Action {
    param([string]$Message)
    if ($Force) { return $true }
    $response = Read-Host "$Message (y/N)"
    return $response -eq 'y' -or $response -eq 'Y'
}

# --- Main ---

try {
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Cleanup" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""

    if (-not (Test-Path $ConfigPath)) {
        Write-Fail "Config file not found at $ConfigPath. Nothing to clean up."
        exit 1
    }

    $config = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json
    Write-Ok "Config loaded."
    Write-Info "  Tenant ID:     $($config.tenantId)"
    Write-Info "  Client ID:     $($config.clientId)"
    Write-Info "  App Object ID: $($config.appObjectId)"
    Write-Info "  Action Repo:   $($config.actionRepo)"
    Write-Info "  Consumer Repo: $($config.consumerRepo)"
    Write-Info "  DLP Policy:    $($config.policyName)"
    Write-Host ""

    $cleaned = @()

    # --- 1. Azure AD App ---
    if ($DeleteApp) {
        if (Confirm-Action "Delete the entire app registration '$($config.clientId)'?") {
            Write-Step "Deleting app registration..."
            az ad app delete --id $config.appObjectId 2>$null
            if ($LASTEXITCODE -eq 0) {
                Write-Ok "App registration deleted."
                $cleaned += "App registration deleted"
            }
            else {
                Write-Warn "Could not delete app registration. It may already be deleted."
            }
        }
    }
    else {
        Write-Step "Removing client secrets from app registration..."
        try {
            $url = "https://graph.microsoft.com/v1.0/applications/$($config.appObjectId)"
            $appJson = az rest --method GET --url $url --output json 2>$null | ConvertFrom-Json
            if ($appJson -and $appJson.passwordCredentials) {
                foreach ($cred in $appJson.passwordCredentials) {
                    $removeUrl = "$url/removePassword"
                    $body = @{ keyId = $cred.keyId } | ConvertTo-Json
                    az rest --method POST --url $removeUrl --body $body --output none 2>$null
                    Write-Ok "  Removed secret: $($cred.displayName) (keyId: $($cred.keyId))"
                }
                $cleaned += "Client secrets removed"
            }
            else {
                Write-Info "No client secrets found on the app."
            }
        }
        catch {
            Write-Warn "Could not remove client secrets: $($_.Exception.Message)"
        }
    }
    Write-Host ""

    # --- 2. GitHub Secrets (on consumer repo) ---
    $consumerRepo = if ($config.consumerRepo) { $config.consumerRepo } elseif ($config.githubRepo) { $config.githubRepo } else { $null }
    if ($consumerRepo) {
        Write-Step "Removing GitHub repository secrets from $consumerRepo..."
        $secretNames = @('AZURE_TENANT_ID', 'AZURE_CLIENT_ID', 'AZURE_CLIENT_SECRET', 'PURVIEW_USER_ID', 'ACTIONS_STEP_DEBUG')
        foreach ($name in $secretNames) {
            gh secret delete $name --repo $consumerRepo 2>$null
            if ($LASTEXITCODE -eq 0) {
                Write-Ok "  Removed secret: $name"
            }
        }
        $cleaned += "GitHub secrets removed from $consumerRepo"
        Write-Host ""

        # --- 3. GitHub Repositories ---
        if ($DeleteRepo) {
            # Delete consumer repo
            if (Confirm-Action "Delete the consumer test repository '$consumerRepo'? This CANNOT be undone.") {
                Write-Step "Deleting consumer repository..."
                gh repo delete $consumerRepo --yes 2>$null
                if ($LASTEXITCODE -eq 0) {
                    Write-Ok "Consumer repository deleted: $consumerRepo"
                    $cleaned += "Consumer repository deleted"
                }
                else {
                    Write-Warn "Could not delete consumer repository. You may need to delete it manually."
                }
            }

            # Optionally delete action (product) repo
            $actionRepo = $config.actionRepo
            if ($actionRepo) {
                if (Confirm-Action "Delete the action (product) repository '$actionRepo'? This CANNOT be undone.") {
                    Write-Step "Deleting action repository..."
                    gh repo delete $actionRepo --yes 2>$null
                    if ($LASTEXITCODE -eq 0) {
                        Write-Ok "Action repository deleted: $actionRepo"
                        $cleaned += "Action repository deleted"
                    }
                    else {
                        Write-Warn "Could not delete action repository. You may need to delete it manually."
                    }
                }
            }
        }
        Write-Host ""
    }

    # --- 4. DLP Policy ---
    if ($DeletePolicy -and $config.policyName) {
        Write-Step "DLP Policy Cleanup"
        Write-Host ""
        Write-Info "To delete the DLP policy, run the following in Security & Compliance PowerShell:"
        Write-Host ""
        Write-Host "  Connect-IPPSSession" -ForegroundColor Yellow
        Write-Host "  Remove-DlpCompliancePolicy -Identity `"$($config.policyName)`" -Confirm:`$false" -ForegroundColor Yellow
        Write-Host ""
        Write-Info "Or delete it from: https://compliance.microsoft.com > DLP > Policies"
        Write-Host ""
        $cleaned += "DLP policy: manual cleanup shown"
    }

    # --- 5. Config file ---
    if (Confirm-Action "Delete the config file ($ConfigPath)?") {
        Remove-Item -Path $ConfigPath -Force
        Write-Ok "Config file deleted."
        $cleaned += "Config file deleted"
    }

    # --- Summary ---
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Cleanup Summary" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""
    if ($cleaned.Count -gt 0) {
        foreach ($item in $cleaned) {
            Write-Ok "  $item"
        }
    }
    else {
        Write-Info "  No resources were cleaned up."
    }
    Write-Host ""

    if (-not $DeleteApp) {
        Write-Info "Tip: The app registration was NOT deleted (only secrets removed)."
        Write-Info "     To fully delete it, re-run with: .\Cleanup.ps1 -DeleteApp"
    }
    Write-Host ""
}
catch {
    Write-Fail "Cleanup failed: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    exit 1
}
