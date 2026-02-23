# Tenant Setup Scripts

Standalone scripts for configuring a **test M365 E5 tenant** and running end-to-end tests
against the Purview Data Security GitHub Action.

## Two-Repo Architecture

These scripts operate across **two separate GitHub repos**:

| Repo | Contents | Created by |
|------|----------|------------|
| **Tenant setup repo** | `tenant-setup/` scripts + docs (this folder) | `Init-GitHubRepo.ps1` |
| **Action repo** | GitHub Action source code (`action.yml`, `src/`, `dist/`) | `Publish-Action.ps1` or manual |

The setup scripts run **from the tenant setup repo** and reference the action by its
`ActionRef` (e.g. `owner/ActionRepo@main`). The consumer test repo (created by Step 4)
pulls the action from the action repo.

Three ways to reference the action for testing:

| Mode | When to use | Command |
|------|------------|---------|
| **A) Already published** | Action code is in a GitHub repo | `-ActionRef "owner/repo@main"` |
| **B) Publish now** | Action code is local, you want a dedicated repo | `-PublishAction` |
| **C) Embed locally** | Action code is local, no separate repo needed | `-LocalActionPath "d:\GithubActionPurview"` |

---

## How to Run

### From Test Tenant's Azure Cloud Shell (Recommended)

1. Open [portal.azure.com](https://portal.azure.com) for the **test tenant** and sign in as **Global Admin**.
2. Click the Cloud Shell icon (`>_`) in the top toolbar. Select **PowerShell**.
3. Upload the `tenant-setup/` folder (and optionally `docs/`) to Cloud Shell.
4. Authenticate and install prerequisites:

```powershell
az login          # already done in Cloud Shell
gh auth login     # follow prompts — choose HTTPS + web browser
Install-Module -Name ExchangeOnlineManagement -Scope CurrentUser -Force
```

5. **(Optional) Create a GitHub repo for these setup scripts** so you can clone them later:

```powershell
cd ~/tenant-setup
.\Init-GitHubRepo.ps1
```

This creates a private repo with just the `tenant-setup/` scripts (no action code).

6. **Ensure the action code is available** (choose one):

```powershell
# A) Action already in a GitHub repo — just note the ActionRef
#    e.g. "myorg/PurviewGithubActions@main"

# B) Publish action code from a local folder to its own repo
.\Publish-Action.ps1 -ActionSourcePath "~/GithubActionPurview"

# C) Embed action locally (no separate action repo)
#    Pass -LocalActionPath to Run-All.ps1 in the next step
```

7. Run the full test pipeline:

```powershell
.\Run-All.ps1 -TestRepoName "purview-test" -ActionRef "owner/PurviewGithubActions@main"
```

### From Local Machine (PowerShell 7+)

```powershell
cd d:\GithubActionPurview\tenant-setup
az login
gh auth login

# Publish the action (if not already in a GitHub repo)
.\Publish-Action.ps1

# Run the test pipeline
.\Run-All.ps1 -TestRepoName "purview-test" -ActionRef "youruser/PurviewGithubActions@main"
```

---

## Quick Start

```powershell
# --- Action already published to a GitHub repo ---
.\Run-All.ps1 -TestRepoName "purview-test" -ActionRef "myorg/PurviewGithubActions@main"

# --- Action code is local, publish it first ---
.\Publish-Action.ps1 -ActionSourcePath "~/GithubActionPurview"
.\Run-All.ps1 -TestRepoName "purview-test" -ActionRef "youruser/PurviewGithubActions@main"

# --- Embed action locally (no separate action repo) ---
.\Run-All.ps1 -TestRepoName "purview-test" -LocalActionPath "~/GithubActionPurview"

# --- Skip DLP setup if policy already exists ---
.\Run-All.ps1 -TestRepoName "purview-test" -ActionRef "myorg/PurviewGithubActions@main" -SkipDlpSetup -SkipWait

# --- Full run with cleanup at the end ---
.\Run-All.ps1 -TestRepoName "purview-test" -ActionRef "myorg/PurviewGithubActions@main" -Cleanup

# --- (Optional) Push these scripts to their own repo ---
.\Init-GitHubRepo.ps1
```

---

## Scripts

### Setup Steps

| Script | Purpose |
|--------|---------|
| `Step1-Activate-Tenant.ps1` | Verify compliance workload is provisioned (first-run activation check) |
| `Step2-Create-AppRegistration.ps1` | Create Azure AD app, grant Purview permissions, find test user |
| `Step3-Create-DLPPolicy.ps1` | Create DLP policy with ThirdPartyApps location via Compliance PS |
| `Step4-Create-TestRepo.ps1` | Create consumer GitHub test repo with 9 workflows + secrets |
| `Step5-Run-Tests.ps1` | Trigger 7 dispatch-based test workflows and report results |
| `Step6-Run-PR-Test.ps1` | Create a test PR to trigger the `test-pr-diff.yml` workflow |
| `Step7-Cleanup.ps1` | **Teardown** — delete secrets, repo, DLP policy, app registration |
| `Run-All.ps1` | **Master script** — chains all steps in order (10-step pipeline) |

### Repo Bootstrap & Action Publishing

| Script | Purpose |
|--------|---------|
| `Init-GitHubRepo.ps1` | **Bootstrap** — create a GitHub repo for the tenant-setup scripts (no action code) |
| `Publish-Action.ps1` | Build and push the action source code to its own GitHub repo (creates the `ActionRef`) |

### Utility Scripts

| Script | Purpose |
|--------|---------|
| `Validate-Setup.ps1` | Smoke-test auth, Graph API permissions, user license, DLP policy, and repo before running tests |
| `Diagnose.ps1` | Collect diagnostic information (app status, permissions, secrets, DLP, recent runs) for troubleshooting |
| `Rotate-ClientSecret.ps1` | Create a new client secret, update the GitHub repo secret, optionally revoke old secrets |
| `Retry-FailedTests.ps1` | Re-run only workflows that failed in the most recent test run |
| `Run-PushTest.ps1` | Push content to trigger the `test-push-diff.yml` workflow |
| `Helpers.ps1` | Shared utility functions (config validation, CLI checks) — dot-sourced by other scripts |

All scripts read/write a shared `tenant-setup\config.json` for state. The client secret is
**never written to config.json** — it is set directly as a GitHub repository secret.

---

## Step-by-Step

### Action Source (before Step 1)

Before running the setup pipeline, the action code must be referenceable. The action
lives in its **own separate repo** (not in the tenant-setup repo).

**Option A — Action already in a GitHub repo:**

Skip this section. Provide `-ActionRef "owner/repo@main"` to the scripts.

**Option B — Publish the action to its own repo:**

```powershell
.\Publish-Action.ps1 -ActionSourcePath "~/GithubActionPurview" -ActionRepoName "PurviewGithubActions"
```

Builds `dist/` if needed, creates a GitHub repo for the action, and pushes it.
Prints the `ActionRef` to use in subsequent steps.

**Option C — Embed locally (no action repo needed):**

```powershell
.\Step4-Create-TestRepo.ps1 -TestRepoName "purview-test" -LocalActionPath "~/GithubActionPurview"
```

Requires `dist/index.js` to exist. If it doesn't and Node.js is available, the script
will try to build automatically (`npm ci && npm run package`). Workflows use `uses: ./`.

> **Note:** `Init-GitHubRepo.ps1` creates a repo for the **tenant-setup scripts only**,
> not the action code. Use `Publish-Action.ps1` to publish the action.

### Step 1 — Activate Tenant (fresh tenants only)

```powershell
.\Step1-Activate-Tenant.ps1
```

Checks that the compliance workload is provisioned. On a brand-new E5 tenant, you must
visit [compliance.microsoft.com](https://compliance.microsoft.com) as Global Admin and
accept the first-run terms. Then wait 24–72 hours before DLP cmdlets work.

> **Licensing note:** The Purview DLP evaluation Graph API
> (`/dataSecurityAndGovernance/processContent`) may require the **M365 E5 Compliance**
> add-on in addition to standard M365 E5. If the action returns 403, verify your tenant has
> the Compliance add-on license.

### Step 2 — Azure AD App Registration

```powershell
.\Step2-Create-AppRegistration.ps1
# Or specify a user explicitly:
.\Step2-Create-AppRegistration.ps1 -UserId "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
```

Creates an Azure AD app registration with:
- Purview API permissions (auto-discovered from Graph service principal)
- Admin consent granted automatically
- A 1-year client secret (printed once — copy it)

Output: `config.json` with tenantId, clientId, userId.

### Step 3 — DLP Policy

```powershell
.\Step3-Create-DLPPolicy.ps1
# Or with an admin UPN:
.\Step3-Create-DLPPolicy.ps1 -AdminUpn "admin@contoso.onmicrosoft.com"
```

Connects to Compliance PowerShell (browser auth required once) and creates:
- A DLP policy covering Exchange + Third-party apps
- A rule that blocks credit card numbers

Wait **30–60 minutes** after creation before running tests that expect `blocked` results.

### Step 4 — Create Test GitHub Repo

```powershell
# Remote action reference (action already published)
.\Step4-Create-TestRepo.ps1 -TestRepoName "purview-test" -ActionRef "owner/PurviewGithubActions@main" -ClientSecret "your-secret"

# Local embed (action NOT published — copies action.yml + dist/ into consumer repo)
.\Step4-Create-TestRepo.ps1 -TestRepoName "purview-test" -LocalActionPath "d:\GithubActionPurview" -ClientSecret "your-secret"
```

Creates a private consumer GitHub repo with:
- 9 test workflows (using `uses: owner/repo@main` or `uses: ./` depending on mode)
- Sample project files
- 5 GitHub secrets (`AZURE_TENANT_ID`, `AZURE_CLIENT_ID`, `AZURE_CLIENT_SECRET`, `PURVIEW_USER_ID`, `ACTIONS_STEP_DEBUG`)

When using `-LocalActionPath`, the action's `action.yml` and `dist/` are copied into the
consumer repo root. If `dist/index.js` doesn't exist and Node.js is available, the script
builds it automatically.

### Step 5 — Run Tests

```powershell
.\Step5-Run-Tests.ps1
```

Triggers all 7 `workflow_dispatch` test workflows, polls for completion, and prints a
pass/fail summary table.

### Step 6 — PR Diff Test

```powershell
.\Step6-Run-PR-Test.ps1
```

Creates a branch with synthetic credit card content, opens a PR, monitors the
`test-pr-diff.yml` workflow run, and closes/deletes the branch when done.

### Step 7 — Cleanup / Teardown

```powershell
.\Step7-Cleanup.ps1

# Non-interactive (CI-friendly):
.\Step7-Cleanup.ps1 -Force -DeleteRepo -DeleteApp

# Keep the app registration:
.\Step7-Cleanup.ps1 -Force -DeleteRepo
```

Reverses all setup by:
- Removing GitHub repository secrets
- Deleting the consumer test repo (optional, prompts by default)
- Deleting the DLP policy and rule
- Revoking client secrets
- Deleting the Azure AD app registration (optional, prompts by default)

---

## Utility Scripts

### Validate Setup (Smoke Test)

```powershell
.\Validate-Setup.ps1
.\Validate-Setup.ps1 -ClientSecret "your-secret"
```

Verifies the full setup is working before running tests:
- Config.json field validation
- Azure AD token acquisition (client credentials)
- Graph API permission check (Protection Scopes endpoint)
- Test user license verification
- DLP policy status check
- GitHub repo and secrets existence

### Diagnose

```powershell
.\Diagnose.ps1
.\Diagnose.ps1 -AdminUpn "admin@contoso.onmicrosoft.com"
```

Collects and prints a diagnostic report:
- CLI tool versions and authentication status
- config.json contents (secrets redacted)
- App registration details (permissions, service principal, consent, secret expiry)
- Test user license assignments
- DLP policy and rule status
- GitHub repo workflows, recent run results, and secret existence

### Rotate Client Secret

```powershell
.\Rotate-ClientSecret.ps1

# Rotate and revoke all previous secrets:
.\Rotate-ClientSecret.ps1 -RevokeOld -Force
```

Performs zero-downtime secret rotation:
1. Creates a new 1-year client secret
2. Updates `AZURE_CLIENT_SECRET` in the GitHub repo
3. Optionally revokes old secrets

### Retry Failed Tests

```powershell
.\Retry-FailedTests.ps1
```

Checks the most recent run of each dispatch-based workflow. If any concluded
with something other than `success`, those workflows are re-triggered and monitored.

Common use case: DLP policy hadn't propagated, so `test-blocked` and
`test-fail-on-block` failed. After waiting, run this to retry only those two.

### Push Diff Test

```powershell
.\Run-PushTest.ps1
.\Run-PushTest.ps1 -KeepBranch
```

Pushes content to a `test-push-diff/<guid>` branch to trigger the `test-push-diff.yml`
workflow. Polls for completion and cleans up the branch.

---

## Test Workflows

| Workflow | Trigger | Expected Result | Content Source | Notes |
|----------|---------|----------------|----------------|-------|
| `test-allowed.yml` | `workflow_dispatch` | `action-taken: allowed` | `custom` | Benign content |
| `test-blocked.yml` | `workflow_dispatch` | `action-taken: blocked` | `custom` | Credit card, DLP must be propagated |
| `test-audit-only.yml` | `workflow_dispatch` | `action-taken: audit-only` | `custom` | No user-id, guest path |
| `test-user-map.yml` | `workflow_dispatch` | `scopes-applicable: true` | `custom` | GitHub-to-Azure user mapping |
| `test-chunking.yml` | `workflow_dispatch` | `chunks-processed > 1` | `custom` | ~10KB content, 1KB chunks |
| `test-fail-on-block.yml` | `workflow_dispatch` | Scan step fails | `custom` | `fail-on-block: true` |
| `test-file-scan.yml` | `workflow_dispatch` | `action-taken: allowed` | `files` | Scans `src/**/*.js` from repo |
| `test-pr-diff.yml` | `pull_request` | Depends on PR content | `pr-diff` | Triggered by `Step6-Run-PR-Test.ps1` |
| `test-push-diff.yml` | `push` (to `test-push-diff/*`) | `chunks-processed > 0` | `push-diff` | Triggered by `Run-PushTest.ps1` |

---

## Run-All Pipeline

The master `Run-All.ps1` script chains up to 11 steps:

| Step | Script | Skippable |
|------|--------|-----------|
| 0 | `Publish-Action.ps1` | Only runs with `-PublishAction` |
| 1 | `Step1-Activate-Tenant.ps1` | `-SkipTenantActivation` |
| 2 | `Step2-Create-AppRegistration.ps1` | No |
| 3 | `Step3-Create-DLPPolicy.ps1` | `-SkipDlpSetup` |
| 4 | `Step4-Create-TestRepo.ps1` | No (pass `-LocalActionPath` for embed mode) |
| 5 | DLP propagation wait | `-SkipWait` |
| 6 | `Validate-Setup.ps1` | `-SkipValidation` |
| 7 | `Step5-Run-Tests.ps1` (7 dispatch workflows) | No |
| 8 | `Step6-Run-PR-Test.ps1` | `-SkipPrDiffTest` |
| 9 | `Run-PushTest.ps1` | `-SkipPushDiffTest` |
| 10 | `Step7-Cleanup.ps1` | Only runs with `-Cleanup` |

---

## Configuration (`config.json`)

Written by `Step2-Create-AppRegistration.ps1`, updated by subsequent steps:

```json
{
  "tenantId": "...",
  "clientId": "...",
  "appObjectId": "...",
  "userId": "...",
  "userUpn": "...",
  "permissionNames": ["InformationProtectionPolicy.Read.All", "..."],
  "consumerRepo": "owner/purview-test",
  "actionRef": "owner/PurviewGithubActions@main",
  "setupRepo": "owner/PurviewTenantSetup",
  "policyName": "Test - Block Credit Cards in GitHub",
  "createdAt": "2026-01-01T00:00:00Z"
}
```

The client secret is **never stored in config.json**.
