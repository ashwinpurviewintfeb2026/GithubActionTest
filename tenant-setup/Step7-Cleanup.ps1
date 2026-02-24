<#
.SYNOPSIS
    Cleans up all Azure and GitHub resources created by the tenant-setup scripts.

.DESCRIPTION
    Reverses the setup performed by Steps 2-4:
      1. Deletes GitHub repository secrets (AZURE_TENANT_ID, AZURE_CLIENT_ID, etc.)
      2. Deletes the consumer test GitHub repository (optional)
      3. Disables and deletes the DLP policy and rule
      4. Revokes the client secret from the app registration
      5. Deletes the Azure AD app registration (optional)

    Reads config.json for resource identifiers. Each step can be skipped
    individually, and destructive actions prompt for confirmation.

.PARAMETER ConfigPath
    Path to config.json.

.PARAMETER DeleteRepo
    Delete the consumer GitHub test repository. Default: prompt.

.PARAMETER DeleteApp
    Delete the Azure AD app registration. Default: prompt.

.PARAMETER Force
    Skip all confirmation prompts (use in CI or when you know what you are doing).

.PARAMETER SkipDlp
    Skip DLP policy deletion (e.g. if you want to keep it for other tests).

.PARAMETER AdminUpn
    Compliance Admin UPN for DLP policy deletion (pre-fills Connect-IPPSSession).

.EXAMPLE
    .\Step7-Cleanup.ps1
    .\Step7-Cleanup.ps1 -Force -DeleteRepo -DeleteApp
    .\Step7-Cleanup.ps1 -SkipDlp
#>
[CmdletBinding()]
param(
    [Parameter()]
    [string]$ConfigPath = "$PSScriptRoot\config.json",

    [Parameter()]
    [switch]$DeleteRepo,

    [Parameter()]
    [switch]$DeleteApp,

    [Parameter()]
    [switch]$Force,

    [Parameter()]
    [switch]$SkipDlp,

    [Parameter()]
    [string]$AdminUpn
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Helpers.ps1"

function Confirm-Action {
    param([string]$Prompt)
    if ($Force) { return $true }
    $answer = Read-Host "$Prompt (y/N)"
    return $answer -eq 'y' -or $answer -eq 'Y'
}

try {
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Step 7: Cleanup / Teardown" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""

    if (-not (Test-Path $ConfigPath)) {
        Write-Warn "config.json not found at $ConfigPath. Nothing to clean up."
        exit 0
    }
    $config = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json
    Write-Ok "Config loaded."
    Write-Host ""

    $errors = @()

    # ── 1. GitHub Secrets ────────────────────────────────────────────────────
    $repo = $config.consumerRepo
    if ($repo) {
        Write-Step "Removing GitHub repository secrets from $repo..."
        $secretNames = @('AZURE_TENANT_ID', 'AZURE_CLIENT_ID', 'AZURE_CLIENT_SECRET', 'PURVIEW_USER_ID', 'ACTIONS_STEP_DEBUG')
        foreach ($name in $secretNames) {
            gh secret delete $name --repo $repo 2>$null
            if ($LASTEXITCODE -eq 0) { Write-Ok "  Deleted secret: $name" }
            else                     { Write-Info "  Secret not found or already deleted: $name" }
        }
        Write-Host ""

        # ── 2. GitHub Repository ─────────────────────────────────────────────
        $shouldDeleteRepo = $DeleteRepo
        if (-not $DeleteRepo -and -not $Force) {
            $shouldDeleteRepo = Confirm-Action "Delete GitHub repository '$repo'?"
        }
        if ($shouldDeleteRepo) {
            Write-Step "Deleting GitHub repository $repo..."
            gh repo delete $repo --yes 2>$null
            if ($LASTEXITCODE -eq 0) { Write-Ok "Repository deleted." }
            else {
                Write-Warn "Could not delete repository. Delete manually: https://github.com/$repo/settings"
                $errors += "GitHub repo deletion failed"
            }
        }
        else {
            Write-Info "Skipping repository deletion."
        }
        Write-Host ""
    }
    else {
        Write-Info "No consumer repo in config — skipping GitHub cleanup."
        Write-Host ""
    }

    # ── 3. DLP Policy ────────────────────────────────────────────────────────
    if (-not $SkipDlp -and $config.policyName) {
        Write-Step "Removing DLP policy '$($config.policyName)'..."

        # Ensure ExchangeOnlineManagement is available
        $mod = Get-Module -ListAvailable -Name 'ExchangeOnlineManagement' -ErrorAction SilentlyContinue
        if (-not $mod) {
            Write-Warn "ExchangeOnlineManagement not installed. Skipping DLP cleanup."
            Write-Info "Install it and re-run, or delete the policy manually in purview.microsoft.com."
            $errors += "ExchangeOnlineManagement not installed"
        }
        else {
            $connected = $false
            try {
                Get-DlpCompliancePolicy -ErrorAction Stop | Out-Null
                $connected = $true
            }
            catch {
                try {
                    Import-Module ExchangeOnlineManagement -Force -ErrorAction Stop
                    if ($AdminUpn) { Connect-IPPSSession -UserPrincipalName $AdminUpn -ErrorAction Stop }
                    else           { Connect-IPPSSession -ErrorAction Stop }
                    $connected = $true
                }
                catch {
                    Write-Warn "Could not connect to IPPS: $($_.Exception.Message)"
                    Write-Info "Delete the DLP policy manually in purview.microsoft.com."
                    $errors += "IPPS connection failed"
                }
            }

            if ($connected) {
                try {
                    # Delete rules first
                    $rules = Get-DlpComplianceRule -Policy $config.policyName -ErrorAction SilentlyContinue
                    foreach ($rule in $rules) {
                        Remove-DlpComplianceRule -Identity $rule.Name -Confirm:$false -ErrorAction Stop
                        Write-Ok "  Deleted rule: $($rule.Name)"
                    }

                    # Delete policy
                    Remove-DlpCompliancePolicy -Identity $config.policyName -Confirm:$false -ErrorAction Stop
                    Write-Ok "  Deleted policy: $($config.policyName)"
                }
                catch {
                    if ($_.Exception.Message -match 'not found|does not exist') {
                        Write-Info "  Policy '$($config.policyName)' already deleted."
                    }
                    else {
                        Write-Warn "  Failed to delete policy: $($_.Exception.Message)"
                        $errors += "DLP policy deletion failed"
                    }
                }
            }
        }
        Write-Host ""
    }
    else {
        Write-Info "Skipping DLP policy cleanup."
        Write-Host ""
    }

    # ── 4. Client Secret ─────────────────────────────────────────────────────
    if ($config.appObjectId) {
        Write-Step "Revoking client secrets from app registration..."
        try {
            $url = "https://graph.microsoft.com/v1.0/applications/$($config.appObjectId)/passwordCredentials"
            $resp = az rest --method GET --url $url --output json 2>$null | ConvertFrom-Json
            if ($resp -and $resp.value -and $resp.value.Count -gt 0) {
                foreach ($cred in $resp.value) {
                    $removeUrl = "https://graph.microsoft.com/v1.0/applications/$($config.appObjectId)/removePassword"
                    $body = @{ keyId = $cred.keyId } | ConvertTo-Json
                    az rest --method POST --url $removeUrl --body $body --output none 2>$null
                    if ($LASTEXITCODE -eq 0) {
                        Write-Ok "  Revoked secret: $($cred.displayName) (hint: $($cred.hint))"
                    }
                    else {
                        Write-Warn "  Failed to revoke secret: $($cred.displayName)"
                        $errors += "Secret revocation failed"
                    }
                }
            }
            else {
                Write-Info "  No client secrets found."
            }
        }
        catch {
            Write-Warn "  Could not query secrets: $($_.Exception.Message)"
            $errors += "Secret query failed"
        }
        Write-Host ""

        # ── 5. App Registration ──────────────────────────────────────────────
        $shouldDeleteApp = $DeleteApp
        if (-not $DeleteApp -and -not $Force) {
            $shouldDeleteApp = Confirm-Action "Delete Azure AD app registration (ClientId: $($config.clientId))?"
        }
        if ($shouldDeleteApp) {
            Write-Step "Deleting Azure AD app registration..."
            az ad app delete --id $config.appObjectId 2>$null
            if ($LASTEXITCODE -eq 0) { Write-Ok "App registration deleted." }
            else {
                Write-Warn "Could not delete app. Delete manually in Entra portal."
                $errors += "App registration deletion failed"
            }
        }
        else {
            Write-Info "Skipping app registration deletion."
        }
        Write-Host ""
    }
    else {
        Write-Info "No appObjectId in config — skipping Azure AD cleanup."
        Write-Host ""
    }

    # ── Summary ──────────────────────────────────────────────────────────────
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Step 7 Complete" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""

    if ($errors.Count -eq 0) {
        Write-Ok "All resources cleaned up successfully."
    }
    else {
        Write-Warn "Completed with $($errors.Count) issue(s):"
        foreach ($e in $errors) { Write-Info "  - $e" }
    }

    # Offer to remove config.json
    if (-not $Force) {
        $removeConfig = Confirm-Action "Delete config.json?"
        if ($removeConfig) {
            Remove-Item -Path $ConfigPath -Force
            Write-Ok "config.json deleted."
        }
    }
    else {
        Remove-Item -Path $ConfigPath -Force -ErrorAction SilentlyContinue
        Write-Ok "config.json deleted."
    }
    Write-Host ""
}
catch {
    Write-Fail "Failed: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    exit 1
}
