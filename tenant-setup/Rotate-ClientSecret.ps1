<#
.SYNOPSIS
    Rotates the Azure AD client secret and updates the GitHub repository secret.

.DESCRIPTION
    Performs a zero-downtime secret rotation:
      1. Creates a new client secret on the app registration
      2. Updates the AZURE_CLIENT_SECRET GitHub repository secret
      3. Optionally revokes the old secret(s)

    This is useful when the original secret (created by Step2) is about to expire
    or has been compromised.

    Run from Azure Cloud Shell or any environment with az CLI and gh CLI authenticated.

.PARAMETER ConfigPath
    Path to config.json.

.PARAMETER RevokeOld
    Revoke all previous client secrets after rotation. Default: prompt.

.PARAMETER Force
    Skip confirmation prompts.

.EXAMPLE
    .\Rotate-ClientSecret.ps1
    .\Rotate-ClientSecret.ps1 -RevokeOld -Force
#>
[CmdletBinding()]
param(
    [Parameter()]
    [string]$ConfigPath = "$PSScriptRoot\config.json",

    [Parameter()]
    [switch]$RevokeOld,

    [Parameter()]
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Helpers.ps1"

try {
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Rotate Client Secret" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""

    $config = Test-ConfigJson -ConfigPath $ConfigPath -RequiredFields @('clientId', 'appObjectId')
    Write-Ok "Config loaded."
    Write-Info "App: $($config.clientId)"
    Write-Host ""

    # Verify az CLI
    Test-AzCli | Out-Null
    Write-Ok "az CLI authenticated."
    Write-Host ""

    # List current secrets
    Write-Step "Current client secrets:"
    $credsUrl = "https://graph.microsoft.com/v1.0/applications/$($config.appObjectId)/passwordCredentials"
    $creds = az rest --method GET --url $credsUrl --output json 2>$null | ConvertFrom-Json
    $oldSecrets = @()
    if ($creds -and $creds.value -and $creds.value.Count -gt 0) {
        foreach ($c in $creds.value) {
            $expiry = [datetime]::Parse($c.endDateTime)
            $daysLeft = ($expiry - (Get-Date)).Days
            Write-Info "  $($c.displayName) — hint: $($c.hint)*** — expires: $($expiry.ToString('yyyy-MM-dd')) ($daysLeft days)"
            $oldSecrets += $c
        }
    }
    else {
        Write-Info "  No existing secrets."
    }
    Write-Host ""

    # Create new secret
    Write-Step "Creating new client secret (valid 1 year)..."
    $expiry = (Get-Date).AddYears(1).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    $body = @{ passwordCredential = @{
        displayName = "github-action-rotated-$(Get-Date -Format 'yyyyMMdd')"
        endDateTime = $expiry
    } } | ConvertTo-Json -Depth 5
    $addUrl = "https://graph.microsoft.com/v1.0/applications/$($config.appObjectId)/addPassword"
    $result = az rest --method POST --url $addUrl --body $body --output json 2>$null | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0 -or -not $result) { throw "Failed to create new client secret." }

    $newSecret = $result.secretText
    Write-Host ""
    Write-Host "  ╔═══════════════════════════════════════════════════╗" -ForegroundColor Yellow
    Write-Host "  ║  NEW SECRET — copy this now if needed manually    ║" -ForegroundColor Yellow
    Write-Host "  ║                                                   ║" -ForegroundColor Yellow
    Write-Host "  ║  $newSecret" -ForegroundColor White
    Write-Host "  ╚═══════════════════════════════════════════════════╝" -ForegroundColor Yellow
    Write-Host ""

    # Update GitHub secret
    if ($config.consumerRepo) {
        Write-Step "Updating AZURE_CLIENT_SECRET in GitHub repo $($config.consumerRepo)..."
        $newSecret | gh secret set AZURE_CLIENT_SECRET --repo $config.consumerRepo 2>$null
        if ($LASTEXITCODE -eq 0) { Write-Ok "GitHub secret updated." }
        else {
            Write-Warn "Failed to update GitHub secret. Update manually:"
            Write-Info "  gh secret set AZURE_CLIENT_SECRET --repo $($config.consumerRepo)"
        }
    }
    else {
        Write-Warn "No consumerRepo in config. Update the GitHub secret manually."
    }
    Write-Host ""

    # Revoke old secrets
    if ($oldSecrets.Count -gt 0) {
        $shouldRevoke = $RevokeOld
        if (-not $RevokeOld -and -not $Force) {
            $answer = Read-Host "Revoke $($oldSecrets.Count) old secret(s)? (y/N)"
            $shouldRevoke = $answer -eq 'y' -or $answer -eq 'Y'
        }

        if ($shouldRevoke) {
            Write-Step "Revoking old secrets..."
            foreach ($old in $oldSecrets) {
                $removeUrl = "https://graph.microsoft.com/v1.0/applications/$($config.appObjectId)/removePassword"
                $removeBody = @{ keyId = $old.keyId } | ConvertTo-Json
                az rest --method POST --url $removeUrl --body $removeBody --output none 2>$null
                if ($LASTEXITCODE -eq 0) { Write-Ok "  Revoked: $($old.displayName) (hint: $($old.hint)***)" }
                else                     { Write-Warn "  Failed to revoke: $($old.displayName)" }
            }
        }
        else {
            Write-Info "Old secrets left intact."
        }
    }

    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host " Rotation Complete" -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Ok "New secret created and GitHub repo updated."
    Write-Info "Re-run tests with Step5-Run-Tests.ps1 to verify the new secret works."
    Write-Host ""
}
catch {
    Write-Fail "Failed: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    exit 1
}
