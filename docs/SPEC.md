# Purview Data Security GitHub Action - Feature Specification

## 1. Overview

A GitHub Action (TypeScript) that integrates Microsoft Purview Data Security capabilities into GitHub workflows. It sends content from GitHub repositories (PRs, commits, files) to Microsoft Purview for data protection policy evaluation via Microsoft Graph APIs. The action replicates the orchestration pattern from the M365-DCS Purview SDK (`ScopedProcessingHandler`) but in a lightweight, stateless GitHub Action form.

### Action Name (Proposed)
`purview-data-security-action`

---

## 2. Workflow Summary

```
GitHub Event (PR, push, etc.)
  |
  v
[1] Authenticate with Microsoft Graph (Azure AD client credentials)
  |
  v
[2] Collect content from GitHub (diff, files, PR body, etc.)
  |
  v
[3] Chunk content if it exceeds configurable size limit (default: 4KB per chunk)
  |
  v
[4] Determine user context (map GitHub actor to Azure AD user, if available)
  |
  v
  +--> [HAS USER CONTEXT?]
  |        |
  |        +--> YES --> [5a] Call Protection Scopes Compute API
  |        |               |
  |        |               +--> [SCOPES APPLICABLE?]
  |        |                       |
  |        |                       +--> YES --> [6a] Call Process Content API
  |        |                       |               |
  |        |                       |               +--> Return policy actions (block/restrict/allow)
  |        |                       |
  |        |                       +--> NO --> [6b] Call Content Activity API (audit only)
  |        |
  |        +--> NO --> [5b] Call Content Activity API (audit as guest user)
  |
  v
[7] Report results (GitHub Action output, PR comment, check status)
```

---

## 3. Authentication

### 3.1 Prerequisites

Users must register a **3rd-party (3P) application** in Azure Entra ID with the following:

| Setting | Value |
|---------|-------|
| Application type | Confidential client (client credentials flow) |
| Token endpoint | `https://login.microsoftonline.com/{tenantId}/oauth2/v2.0/token` |
| Resource/scope | `https://graph.microsoft.com/.default` |

### 3.2 Required Microsoft Graph API Permissions (Application)

| Permission | Type | Used For |
|------------|------|----------|
| `ProtectionScopes.Compute.User` (minimum) | Application | Protection Scopes Compute API |
| `ProtectionScopes.Compute.All` (higher priv) | Application | Protection Scopes Compute API for all users |
| `Content.Process.User` (minimum) | Application | Process Content API |
| `Content.Process.All` (higher priv) | Application | Process Content API for all users |
| `ContentActivity.Write` | Application | Content Activity (Audit) API |

### 3.3 Auth Flow in the GitHub Action

The action uses **OAuth 2.0 Client Credentials Grant**:

```
POST https://login.microsoftonline.com/{tenantId}/oauth2/v2.0/token
Content-Type: application/x-www-form-urlencoded

client_id={clientId}
&client_secret={clientSecret}
&scope=https://graph.microsoft.com/.default
&grant_type=client_credentials
```

Secrets stored as GitHub repository/org secrets:
- `AZURE_TENANT_ID`
- `AZURE_CLIENT_ID`
- `AZURE_CLIENT_SECRET`

---

## 4. GitHub Action Inputs

```yaml
inputs:
  # --- Authentication ---
  azure-tenant-id:
    description: 'Azure AD Tenant ID'
    required: true
  azure-client-id:
    description: 'Azure AD Application (client) ID'
    required: true
  azure-client-secret:
    description: 'Azure AD Application client secret'
    required: true

  # --- User Context ---
  user-id:
    description: >
      Azure AD User ID (GUID) or UPN of the user performing the action.
      If not provided, the action will run in guest/audit-only mode.
    required: false
    default: ''
  github-to-azure-user-map:
    description: >
      JSON mapping of GitHub usernames to Azure AD User IDs/UPNs.
      Example: {"octocat": "user@contoso.com"}
      If provided, the action will attempt to resolve the GitHub actor to an Azure AD user.
    required: false
    default: ''

  # --- Content Configuration ---
  content-source:
    description: 'Source of content to scan: "pr-diff", "push-diff", "files", or "custom"'
    required: false
    default: 'pr-diff'
  file-patterns:
    description: 'Glob patterns for files to scan (when content-source is "files")'
    required: false
    default: '**/*'
  custom-content:
    description: 'Custom text content to scan (when content-source is "custom")'
    required: false
    default: ''
  chunk-size-kb:
    description: 'Maximum chunk size in KB for content splitting (1-100)'
    required: false
    default: '4'

  # --- Application Identity ---
  app-name:
    description: 'Name of the integrated application (shown in Purview)'
    required: false
    default: 'GitHub Purview Action'
  app-version:
    description: 'Version of the integrated application'
    required: false
    default: '1.0.0'
  app-location:
    description: >
      Application location value for policy matching.
      This is the Azure AD App ID or URL that policies are scoped to.
    required: true
  app-location-type:
    description: 'Type of application location: "application", "domain", or "url"'
    required: false
    default: 'application'

  # --- Behavior ---
  fail-on-block:
    description: 'Fail the GitHub Action if Purview returns a block action'
    required: false
    default: 'true'
  activity-type:
    description: 'Activity type: "uploadText", "uploadFile", "downloadText", "downloadFile"'
    required: false
    default: 'uploadText'
```

---

## 5. GitHub Action Outputs

```yaml
outputs:
  policy-result:
    description: 'JSON string of full policy evaluation result'
  action-taken:
    description: '"allowed", "blocked", "restricted", or "audit-only"'
  scopes-applicable:
    description: '"true" if protection scopes were applicable, "false" otherwise'
  correlation-id:
    description: 'Correlation ID for tracking the request in Purview'
  chunks-processed:
    description: 'Number of content chunks processed'
```

---

## 6. Graph API Details

### 6.1 Protection Scopes Compute

**Purpose:** Determine which data protection policies apply to the user and application context.

**Endpoint (User Scope):**
```
POST https://graph.microsoft.com/v1.0/users/{userId}/dataSecurityAndGovernance/protectionScopes/compute
```

**Endpoint (Tenant Scope - network provider pattern):**
```
POST https://graph.microsoft.com/v1.0/security/dataSecurityAndGovernance/protectionScopes/compute
```

**Request Body:**
```json
{
  "activities": "uploadText,downloadText",
  "locations": [
    {
      "@odata.type": "microsoft.graph.policyLocationApplication",
      "value": "{appLocationId}"
    }
  ],
  "integratedAppMetadata": {
    "name": "{appName}",
    "version": "{appVersion}"
  }
}
```

**Response:** Collection of `policyUserScope` objects, each containing:
- `activities` - Which activities this scope covers
- `executionMode` - `"evaluateInline"` or `"evaluateOffline"`
- `locations` - Matching policy locations
- `policyActions` - Pre-computed actions (block, restrict, etc.)

**Scope Applicability Logic:**
- If response `value` array is **non-empty** -> scopes are applicable -> proceed to Process Content
- If response `value` array is **empty** -> no scopes apply -> fall through to Content Activity (audit)
- The response's `ETag` header should be cached and passed as `If-None-Match` to subsequent Process Content calls

### 6.2 Process Content

**Purpose:** Submit content for DLP policy evaluation against the applicable scopes.

**Endpoint:**
```
POST https://graph.microsoft.com/v1.0/users/{userId}/dataSecurityAndGovernance/processContent
```

**Request Headers:**
- `Authorization: Bearer {token}`
- `Content-Type: application/json`
- `If-None-Match: {etag}` (optional, from protection scopes ETag)

**Request Body (text content):**
```json
{
  "contentToProcess": {
    "contentEntries": [
      {
        "@odata.type": "microsoft.graph.processConversationMetadata",
        "identifier": "{guid}",
        "content": {
          "@odata.type": "microsoft.graph.textContent",
          "data": "{text content}"
        },
        "name": "{entry name}",
        "correlationId": "{correlationId}",
        "sequenceNumber": 0,
        "isTruncated": false,
        "createdDateTime": "{ISO 8601}",
        "modifiedDateTime": "{ISO 8601}"
      }
    ],
    "activityMetadata": {
      "activity": "uploadText"
    },
    "deviceMetadata": {
      "deviceType": "Unmanaged",
      "operatingSystemSpecifications": {
        "operatingSystemPlatform": "Linux",
        "operatingSystemVersion": "GitHub Actions Runner"
      },
      "ipAddress": "0.0.0.0"
    },
    "protectedAppMetadata": {
      "name": "{appName}",
      "version": "{appVersion}",
      "applicationLocation": {
        "@odata.type": "microsoft.graph.policyLocationApplication",
        "value": "{appLocationId}"
      }
    },
    "integratedAppMetadata": {
      "name": "{appName}",
      "version": "{appVersion}"
    }
  }
}
```

**Request Body (file content - base64 encoded):**
```json
{
  "contentToProcess": {
    "contentEntries": [
      {
        "@odata.type": "microsoft.graph.processFileMetadata",
        "identifier": "{guid}",
        "content": {
          "@odata.type": "microsoft.graph.textContent",
          "data": "{base64 encoded file content}"
        },
        "name": "{filename}",
        "correlationId": "{correlationId}",
        "sequenceNumber": 0,
        "length": 17352,
        "isTruncated": false,
        "ownerId": "{userId}",
        "createdDateTime": "{ISO 8601}",
        "modifiedDateTime": "{ISO 8601}"
      }
    ],
    "activityMetadata": {
      "activity": "uploadFile"
    },
    "deviceMetadata": { ... },
    "protectedAppMetadata": { ... },
    "integratedAppMetadata": { ... }
  }
}
```

**Response (200 OK):**
```json
{
  "@odata.context": "...",
  "protectionScopeState": "notModified",
  "policyActions": [
    {
      "@odata.type": "#microsoft.graph.dlpAction",
      "action": "restrictWebGrounding"
    }
  ],
  "processingErrors": []
}
```

**Key Response Handling:**
- `200 OK` with `policyActions` -> evaluate actions (block, restrict, allow)
- `202 Accepted` -> content queued for async processing (no immediate result)
- `204 No Content` -> no policy evaluation needed
- `protectionScopeState: "modified"` -> must re-call Protection Scopes Compute to refresh

**Policy Action Types (from SDK):**
- `blockAccess` -> Block the operation
- `restrictAccess` with `restrictionAction: "block"` -> Block variant
- `restrictWebGrounding` -> Restrict web grounding
- `browserRestriction` -> Browser-level restriction
- No actions -> Allow

### 6.3 Content Activity (Audit)

**Purpose:** Log an audit trail when protection scopes don't apply or when there's no user context.

**Endpoint:**
```
POST https://graph.microsoft.com/v1.0/users/{userId}/dataSecurityAndGovernance/activities/contentActivities
```

**Request Body:**
```json
{
  "contentToProcess": {
    "contentEntries": [
      {
        "@odata.type": "microsoft.graph.processConversationMetadata",
        "identifier": "{guid}",
        "name": "{entry name}",
        "correlationId": "{correlationId}",
        "sequenceNumber": 0,
        "isTruncated": false,
        "createdDateTime": "{ISO 8601}",
        "modifiedDateTime": "{ISO 8601}"
      }
    ],
    "activityMetadata": {
      "activity": "uploadText"
    },
    "deviceMetadata": {
      "operatingSystemSpecifications": {
        "operatingSystemPlatform": "Linux",
        "operatingSystemVersion": "GitHub Actions Runner"
      },
      "ipAddress": "0.0.0.0"
    },
    "protectedAppMetadata": {
      "name": "{appName}",
      "version": "{appVersion}",
      "applicationLocation": {
        "@odata.type": "microsoft.graph.policyLocationApplication",
        "value": "{appLocationId}"
      }
    },
    "integratedAppMetadata": {
      "name": "{appName}",
      "version": "{appVersion}"
    }
  }
}
```

**Note:** Content Activity requests do NOT include the `content.data` field - only metadata is sent for audit purposes.

**Response (201 Created):**
```json
{
  "id": "{activityId}",
  "userId": "{userId}",
  "scopeIdentifier": null,
  "contentMetadata": { ... }
}
```

---

## 7. Guest User Handling (No User Context)

When no Azure AD user can be resolved for the GitHub actor:

| Constant | Value |
|----------|-------|
| Guest User ID | `335399cc-d1eb-4376-94ad-95bde25bca87` |
| Guest User Name | `Guest` |
| User Type | `Guest` (enum value 10) |

**Behavior:**
- Skip Protection Scopes API entirely (no user to evaluate scopes for)
- Skip Process Content API entirely
- Call Content Activity API directly using the guest user ID
- The API endpoint becomes: `POST /users/335399cc-d1eb-4376-94ad-95bde25bca87/dataSecurityAndGovernance/activities/contentActivities`
- Action output: `action-taken: "audit-only"`

---

## 8. Content Chunking Strategy

The GitHub Action must handle content that exceeds Graph API size limits.

### 8.1 Chunking Rules

1. **Configurable chunk size**: Default 4KB, configurable via `chunk-size-kb` input (range: 1-100KB)
2. **Each chunk = one API call**: Each chunk becomes a separate `processConversationMetadata` or `processFileMetadata` entry
3. **Correlation via `correlationId`**: All chunks from the same source share the same `correlationId`
4. **Ordering via `sequenceNumber`**: Chunks are sequenced starting from 0
5. **Truncation flag**: Last chunk sets `isTruncated: false`; intermediate chunks have no truncation (each is a complete unit of the chunked content)

### 8.2 Chunking Algorithm

```
Input: raw content string, chunkSizeKB
Output: array of ContentChunk { data, sequenceNumber, isTruncated }

1. Convert chunkSizeKB to bytes (chunkSizeKB * 1024)
2. Encode content as UTF-8
3. Split into chunks of chunkSizeBytes, respecting UTF-8 character boundaries
4. For each chunk[i]:
   - sequenceNumber = i
   - isTruncated = (i < totalChunks - 1)
   - correlationId = shared GUID for this content source
5. Return chunks
```

### 8.3 Per-Chunk Processing

Each chunk follows the full orchestration workflow independently:
- Protection Scopes is called once (result is reused for all chunks of the same user)
- Process Content or Content Activity is called per chunk
- If any chunk returns a "block" action, the overall result is "blocked"

---

## 9. Orchestrator Logic (TypeScript Pseudocode)

```typescript
async function run(): Promise<ActionResult> {
  // Step 1: Authenticate
  const token = await authenticateWithGraph(tenantId, clientId, clientSecret);

  // Step 2: Collect content from GitHub
  const content = await collectContent(contentSource, filePatterns, customContent);

  // Step 3: Chunk content
  const chunks = chunkContent(content, chunkSizeKB);

  // Step 4: Resolve user context
  const userId = resolveUserId(inputUserId, githubActor, userMap);

  // Step 5: Branch based on user context
  if (!userId) {
    // NO USER CONTEXT -> Audit directly as guest
    for (const chunk of chunks) {
      await callContentActivity(token, GUEST_USER_ID, chunk);
    }
    return { actionTaken: 'audit-only', scopesApplicable: false };
  }

  // Step 6: Call Protection Scopes
  const scopes = await callProtectionScopesCompute(token, userId, appLocation);
  const etag = scopes.etag;

  if (scopes.value.length === 0) {
    // NO APPLICABLE SCOPES -> Audit
    for (const chunk of chunks) {
      await callContentActivity(token, userId, chunk);
    }
    return { actionTaken: 'audit-only', scopesApplicable: false };
  }

  // Step 7: Scopes applicable -> Process Content
  let overallResult = 'allowed';
  for (const chunk of chunks) {
    const result = await callProcessContent(token, userId, chunk, etag);

    // Handle scope state change
    if (result.protectionScopeState === 'modified') {
      // Re-fetch scopes (cache invalidated)
      const refreshedScopes = await callProtectionScopesCompute(token, userId, appLocation);
      // If no longer applicable after refresh, switch to audit
      if (refreshedScopes.value.length === 0) {
        await callContentActivity(token, userId, chunk);
        continue;
      }
    }

    if (shouldBlock(result.policyActions)) {
      overallResult = 'blocked';
    } else if (hasRestrictions(result.policyActions)) {
      overallResult = 'restricted';
    }
  }

  return { actionTaken: overallResult, scopesApplicable: true };
}
```

---

## 10. Project Structure

```
purview-data-security-action/
├── action.yml                    # GitHub Action metadata and input/output definitions
├── package.json
├── package-lock.json             # Locked dependency versions (committed)
├── tsconfig.json
├── jest.config.ts                # Jest config with 90% coverage thresholds
├── .eslintrc.json                # ESLint config with eslint-plugin-security
├── .github/
│   ├── dependabot.yml            # Dependabot for npm security updates
│   └── workflows/
│       └── ci.yml                # CI: lint, test (with coverage gate), build, package
├── src/
│   ├── main.ts                   # Composition root (~30 lines, wires real deps, NOT unit tested)
│   ├── orchestrator.ts           # Main orchestration logic (mirrors ScopedProcessingHandler)
│   ├── auth/
│   │   └── graphAuth.ts          # OAuth2 client credentials auth (injectable fetch)
│   ├── api/
│   │   ├── interfaces.ts         # IGraphClient, IProtectionScopesClient, IProcessContentClient, IContentActivityClient
│   │   ├── graphClient.ts        # Base HTTP client (injectable fetch, retry, header extraction)
│   │   ├── protectionScopes.ts   # Protection Scopes Compute API client (implements interface)
│   │   ├── processContent.ts     # Process Content API client (implements interface)
│   │   └── contentActivity.ts    # Content Activity API client (implements interface)
│   ├── content/
│   │   ├── collector.ts          # GitHub content collection (injectable Octokit)
│   │   └── chunker.ts            # Content chunking logic (pure function)
│   ├── models/
│   │   ├── protectionScopes.ts   # TypeScript interfaces for protection scope models
│   │   ├── processContent.ts     # TypeScript interfaces for process content models
│   │   ├── contentActivity.ts    # TypeScript interfaces for content activity models
│   │   └── common.ts             # Shared types (metadata, locations, etc.)
│   ├── utils/
│   │   ├── constants.ts          # Constants (Guest User ID, API paths, etc.)
│   │   ├── inputValidator.ts     # Input validation (GUID regex, enum checks, range checks)
│   │   └── userResolver.ts       # GitHub-to-Azure AD user mapping (pure function)
│   ├── logging/
│   │   └── logger.ts             # Logger interface + @actions/core adapter
│   └── reporting/
│       └── reporter.ts           # GitHub Action outputs + Job Summary rendering
├── __tests__/
│   ├── orchestrator.test.ts
│   ├── auth/
│   │   └── graphAuth.test.ts
│   ├── api/
│   │   ├── graphClient.test.ts
│   │   ├── protectionScopes.test.ts
│   │   ├── processContent.test.ts
│   │   └── contentActivity.test.ts
│   ├── content/
│   │   ├── collector.test.ts
│   │   └── chunker.test.ts
│   ├── utils/
│   │   ├── inputValidator.test.ts
│   │   └── userResolver.test.ts
│   ├── logging/
│   │   └── logger.test.ts
│   └── reporting/
│       └── reporter.test.ts
├── dist/                         # Compiled + bundled JS (committed for GitHub Actions)
│   └── index.js
└── README.md
```

---

## 11. Key Constants (from DCS Codebase)

```typescript
// src/utils/constants.ts

/** Guest user ID used when no Azure AD user context is available */
export const GUEST_USER_ID = '335399cc-d1eb-4376-94ad-95bde25bca87';

/** Guest user display name */
export const GUEST_USER_NAME = 'Guest';

/** Graph API base URL */
export const GRAPH_BASE_URL = 'https://graph.microsoft.com/v1.0';

/** API path segments */
export const API_PATHS = {
  USERS: 'users',
  SECURITY: 'security',
  DATA_SECURITY: 'dataSecurityAndGovernance',
  PROTECTION_SCOPES_COMPUTE: 'protectionScopes/compute',
  PROCESS_CONTENT: 'processContent',
  ACTIVITIES: 'activities/contentActivities',
} as const;

/** User Protection Scopes:  POST /users/{userId}/dataSecurityAndGovernance/protectionScopes/compute */
/** Tenant Protection Scopes: POST /security/dataSecurityAndGovernance/protectionScopes/compute */
/** Process Content:          POST /users/{userId}/dataSecurityAndGovernance/processContent */
/** Content Activity:         POST /users/{userId}/dataSecurityAndGovernance/activities/contentActivities */

/** OData types for content entries */
export const ODATA_TYPES = {
  CONVERSATION_METADATA: 'microsoft.graph.processConversationMetadata',
  FILE_METADATA: 'microsoft.graph.processFileMetadata',
  TEXT_CONTENT: 'microsoft.graph.textContent',
  BINARY_CONTENT: 'microsoft.graph.binaryContent',
  POLICY_LOCATION_APP: 'microsoft.graph.policyLocationApplication',
  POLICY_LOCATION_DOMAIN: 'microsoft.graph.policyLocationDomain',
  POLICY_LOCATION_URL: 'microsoft.graph.policyLocationUrl',
} as const;

/** Activity types */
export enum UserActivityType {
  UploadText = 'uploadText',
  UploadFile = 'uploadFile',
  DownloadText = 'downloadText',
  DownloadFile = 'downloadFile',
}

/** Execution modes from protection scopes */
export enum ExecutionMode {
  EvaluateInline = 'evaluateInline',
  EvaluateOffline = 'evaluateOffline',
}
```

---

## 12. Example GitHub Workflow Usage

```yaml
name: Purview Data Security Check
on:
  pull_request:
    types: [opened, synchronize]

jobs:
  purview-scan:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - name: Purview Data Security Scan
        uses: your-org/purview-data-security-action@v1
        with:
          azure-tenant-id: ${{ secrets.AZURE_TENANT_ID }}
          azure-client-id: ${{ secrets.AZURE_CLIENT_ID }}
          azure-client-secret: ${{ secrets.AZURE_CLIENT_SECRET }}
          user-id: ${{ secrets.PURVIEW_USER_ID }}
          content-source: 'pr-diff'
          app-location: '83ef208a-0396-4893-9d4f-d36efbffc8bd'
          app-location-type: 'application'
          chunk-size-kb: '4'
          fail-on-block: 'true'
          app-name: 'GitHub PR Scanner'
          app-version: '1.0.0'

      - name: Check results
        if: always()
        run: |
          echo "Action taken: ${{ steps.purview-scan.outputs.action-taken }}"
          echo "Scopes applicable: ${{ steps.purview-scan.outputs.scopes-applicable }}"
          echo "Chunks processed: ${{ steps.purview-scan.outputs.chunks-processed }}"
```

---

## 13. Error Handling

| Scenario | Behavior |
|----------|----------|
| Auth failure (401/403) | Fail the action with clear error message about permissions |
| Protection Scopes returns 402 (Payment Required) | Fall through to Content Activity (audit). Log warning. |
| Protection Scopes network error | Retry up to 3 times with exponential backoff. Fail if all retries exhausted. |
| Process Content returns 202 (Accepted) | Log that content was queued for async processing. Set output to "allowed" (no inline block). |
| Process Content returns `protectionScopeState: "modified"` | Re-call Protection Scopes Compute, refresh cache, re-evaluate. |
| Content Activity failure | Log error but don't fail the action (audit is best-effort). |
| Content exceeds max total size | Warn and truncate. Process what fits. |
| Invalid user-id format | Fall through to guest/audit-only mode with warning. |

---

## 14. Decision Matrix

| User Context? | Scopes Applicable? | API Called | Action Output |
|:---:|:---:|---|---|
| Yes | Yes | Protection Scopes -> Process Content | `"allowed"` / `"blocked"` / `"restricted"` |
| Yes | No | Protection Scopes -> Content Activity | `"audit-only"` |
| No | N/A (skipped) | Content Activity (guest user) | `"audit-only"` |

---

## 15. Mapping to DCS SDK Components

| DCS SDK Component (C#) | GitHub Action Equivalent (TypeScript) |
|---|---|
| `PurviewClient` | `src/main.ts` (entry point) |
| `ScopedProcessingHandler.PSPCAsync()` | `src/orchestrator.ts` |
| `ProtectionScopeHandler` + `ProtectionScopeService` | `src/api/protectionScopes.ts` |
| `ProcessContentHandler` + `ProcessContentService` | `src/api/processContent.ts` |
| `UploadSignalHandler` + `UploadActivityService` | `src/api/contentActivity.ts` |
| `AuthTokenRetrieverCreator` | `src/auth/graphAuth.ts` |
| `GraphClient` | `src/api/graphClient.ts` |
| `PurviewSDKConstants` | `src/utils/constants.ts` |
| `ContentToProcess` / `ProcessContentRequest` models | `src/models/processContent.ts` |
| `ApplicableScopeInfo` / scope models | `src/models/protectionScopes.ts` |
| `ContentActivity` / audit models | `src/models/contentActivity.ts` |

---

## 16. Logging & Observability

### 16.1 Logging Strategy

The action uses the `@actions/core` toolkit logging methods, organized into a structured logging layer. All business logic logs through an injected logger interface (not `core` directly) so that logging is unit-testable and the `@actions/core` dependency stays at the boundary.

**Log Levels and When to Use Them:**

| Level | `@actions/core` method | Usage |
|-------|----------------------|-------|
| DEBUG | `core.debug()` | Request/response payloads (redacted), internal state transitions, chunk iteration progress. Only visible when runner has `ACTIONS_STEP_DEBUG=true` secret set. |
| INFO | `core.info()` | Major workflow milestones: auth succeeded, scopes evaluated, content processed, final result. This is what the user sees in a normal run. |
| WARNING | `core.warning()` | Non-fatal issues: 402 from scopes (falling through to audit), 202 async accepted (no inline result), user-id format invalid (falling to guest mode), content truncation. |
| ERROR | `core.error()` | Fatal errors: auth failure, all retries exhausted, malformed API response. Supports `file`, `startLine`, `endLine` annotation properties to point at the workflow file. |
| NOTICE | `core.notice()` | Summary-level findings: "Purview returned BLOCK for 2 of 5 chunks", "Audit-only mode: no user context". Renders as a GitHub annotation on the workflow run. |

### 16.2 Log Groups

Use `core.startGroup()` / `core.endGroup()` to create collapsible sections:

```
[group] Authentication
  INFO: Acquiring token for tenant {tenantId}...
  INFO: Token acquired (expires in 3599s)
[endgroup]

[group] Protection Scopes
  INFO: Computing scopes for user {userId}...
  INFO: 2 scopes applicable (executionMode: evaluateInline)
  DEBUG: ETag: "W/abc123"
[endgroup]

[group] Process Content (5 chunks)
  INFO: Processing chunk 1/5 (4096 bytes)...
  INFO: Chunk 1/5: allowed (no policy actions)
  INFO: Processing chunk 2/5 (4096 bytes)...
  WARNING: Chunk 2/5: BLOCKED (restrictAccess: block)
  ...
[endgroup]

[group] Results
  NOTICE: Policy evaluation complete: BLOCKED (2 of 5 chunks flagged)
[endgroup]
```

### 16.3 Job Summary

Use `core.summary` to write a Markdown summary to the GitHub Actions Job Summary panel:

```typescript
await core.summary
  .addHeading('Purview Data Security Scan')
  .addTable([
    [{data: 'Metric', header: true}, {data: 'Value', header: true}],
    ['Action Taken', 'blocked'],
    ['Scopes Applicable', 'true'],
    ['Chunks Processed', '5'],
    ['Chunks Blocked', '2'],
    ['Correlation ID', correlationId],
  ])
  .write();
```

### 16.4 Secret Masking

All sensitive values must be registered with `core.setSecret()` immediately after reading them, before any logic runs:

```typescript
core.setSecret(clientSecret);   // Mask the Azure client secret
core.setSecret(accessToken);    // Mask the acquired bearer token
```

This ensures that if any downstream code accidentally logs these values, the runner replaces them with `***` in the output.

### 16.5 Structured Logger Interface (Testability)

All business logic modules receive a `Logger` interface, not `@actions/core` directly:

```typescript
interface Logger {
  debug(message: string): void;
  info(message: string): void;
  warning(message: string): void;
  error(message: string): void;
  notice(message: string): void;
  startGroup(name: string): void;
  endGroup(): void;
}
```

In production, the `Logger` is backed by `@actions/core`. In tests, it's a mock/spy that captures log calls for assertion. This keeps the `@actions/core` import confined to `src/main.ts` and `src/logging/logger.ts`.

---

## 17. Unit Testability Constraint

**Requirement: 90%+ of all source code lines must be unit testable** without requiring network access, GitHub runner environment, or Azure credentials.

### 17.1 Design Principles for Testability

1. **Dependency injection everywhere.** No module directly imports `@actions/core`, `@actions/github`, or `fetch` at the module level. Instead:
   - The orchestrator receives its API clients, content collector, and logger as constructor parameters or function arguments.
   - API clients receive the `GraphClient` (HTTP layer) as a constructor parameter.
   - The `GraphClient` receives a `fetch` function as a constructor parameter (defaults to global `fetch` in production; replaced with a mock in tests).
   - `main.ts` is the only file that wires real dependencies together. It is the composition root and is intentionally thin (~30 lines).

2. **Pure functions for all data transformation.** Chunking, user resolution, request body building, response parsing, `shouldBlock()` evaluation -- all are pure functions that take inputs and return outputs with no side effects. These are trivially testable.

3. **Interfaces over concrete types at module boundaries.** Each API client implements an interface (`IProtectionScopesClient`, `IProcessContentClient`, `IContentActivityClient`). The orchestrator depends on the interfaces. Tests inject fakes/mocks.

4. **No global state.** No module-level singletons, no shared mutable state. Token caching is encapsulated in the auth module and exposed through a `TokenProvider` interface.

### 17.2 Testability By Module

| Module | Can be unit tested? | How |
|--------|:---:|-----|
| `models/*` | Yes (100%) | Pure type definitions + builder functions |
| `utils/constants.ts` | Yes (100%) | Static values, no dependencies |
| `utils/userResolver.ts` | Yes (100%) | Pure function: (inputs) -> userId or null |
| `content/chunker.ts` | Yes (100%) | Pure function: (content, config) -> chunks |
| `content/collector.ts` | Yes (95%) | Inject `OctokitClient` interface; mock GitHub API calls |
| `auth/graphAuth.ts` | Yes (95%) | Inject `fetch` function; mock token endpoint response |
| `api/graphClient.ts` | Yes (95%) | Inject `fetch` function; test retry logic, header parsing |
| `api/protectionScopes.ts` | Yes (100%) | Inject `IGraphClient` interface; mock HTTP responses |
| `api/processContent.ts` | Yes (100%) | Inject `IGraphClient` interface; mock HTTP responses |
| `api/contentActivity.ts` | Yes (100%) | Inject `IGraphClient` interface; mock HTTP responses |
| `orchestrator.ts` | Yes (100%) | Inject all three API client interfaces + logger; full workflow testable with fakes |
| `reporting/reporter.ts` | Yes (100%) | Inject `Logger` interface; verify log calls |
| `logging/logger.ts` | Yes (100%) | Thin adapter over `@actions/core`; test the adapter mapping |
| `main.ts` | No (composition root) | ~30 lines of wiring. Covered by E2E tests only. |

**Projected coverage: ~97% of source lines are unit testable.** Only `main.ts` (the DI composition root) and any `@actions/core` adapter glue are excluded.

### 17.3 Test Infrastructure

- **Framework:** Jest with `ts-jest` transformer
- **Mocking:** Jest built-in mocks (`jest.fn()`, `jest.mock()`) for interface fakes
- **Coverage enforcement:** `jest --coverage` with thresholds in `jest.config.ts`:
  ```json
  {
    "coverageThreshold": {
      "global": {
        "branches": 85,
        "functions": 90,
        "lines": 90,
        "statements": 90
      }
    }
  }
  ```
- **CI gate:** `npm test` must pass with coverage thresholds before merge. The GitHub workflow for this repo enforces this.

---

## 18. Security, Privacy & Compliance

### 18.1 Data Handling Principles

This action processes potentially sensitive content (source code, PR diffs, file contents) and transmits it to Microsoft Graph APIs. The following principles govern its design:

1. **No data persistence.** The action does not write content to disk, cache, or any storage beyond what the GitHub runner provides during the job. Content exists only in memory during the action run and in transit to Graph APIs over TLS.

2. **No data exfiltration channels.** The action communicates only with:
   - `login.microsoftonline.com` (Azure AD token endpoint)
   - `graph.microsoft.com` (Microsoft Graph APIs)
   - GitHub API (via `@actions/github`, for content collection only)
   No other outbound network calls are made. No telemetry, analytics, or third-party services.

3. **Content Activity (audit) never sends content data.** Per the spec, the Content Activity API receives only metadata (identifiers, timestamps, activity type). The `content.data` field is explicitly omitted. Content bodies are only sent to the Process Content API, which is a first-party Microsoft DLP evaluation service.

4. **Minimal data in logs.** Content data is NEVER logged at INFO level. At DEBUG level (only enabled when the user explicitly sets `ACTIONS_STEP_DEBUG=true`), request payloads are logged with content bodies truncated to the first 100 characters. Tokens and secrets are masked via `core.setSecret()`.

5. **User-controlled data flow.** The user decides:
   - Which content to scan (`content-source`, `file-patterns`)
   - Which Azure AD tenant receives the data (`azure-tenant-id`)
   - Which user context to associate (`user-id`)
   - Whether to use the action at all (opt-in via workflow configuration)

### 18.2 Secret Handling

| Secret | Stored Where | Masked? | Rotatable? |
|--------|-------------|---------|------------|
| `azure-client-secret` | GitHub repository/org secret | Yes (`core.setSecret`) | Yes (user rotates in Azure AD) |
| Bearer token (acquired at runtime) | In-memory only, never written to disk | Yes (`core.setSecret`) | Automatic (short-lived ~60min) |
| `azure-tenant-id` | GitHub secret (recommended) | Recommended | N/A (immutable GUID) |
| `azure-client-id` | GitHub secret (recommended) | Recommended | N/A (immutable GUID) |

**On secret leakage prevention:**
- `core.setSecret()` is called for `clientSecret` and `accessToken` before any other logic runs.
- The `GraphClient` never logs request `Authorization` headers.
- Error messages from Azure AD token failures are sanitized: the error body is logged but the client secret is already masked by the runner.

### 18.3 Input Validation & Injection Prevention

All action inputs are validated before use:

| Input | Validation |
|-------|-----------|
| `azure-tenant-id` | Must match GUID regex `^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$` |
| `azure-client-id` | Must match GUID regex |
| `user-id` | If provided, must match GUID regex or UPN format `user@domain` |
| `chunk-size-kb` | Must parse to integer in range 1-100 |
| `app-location-type` | Must be one of `"application"`, `"domain"`, `"url"` |
| `activity-type` | Must be one of `"uploadText"`, `"uploadFile"`, `"downloadText"`, `"downloadFile"` |
| `content-source` | Must be one of `"pr-diff"`, `"push-diff"`, `"files"`, `"custom"` |
| `github-to-azure-user-map` | If provided, must parse as valid JSON object with string values |
| `file-patterns` | Sanitized to prevent path traversal (no `..` segments) |

No input is ever interpolated into shell commands. All HTTP request bodies are constructed via typed object builders and serialized with `JSON.stringify()` -- no string concatenation of user input into JSON.

### 18.4 Dependency Security

1. **Minimal dependencies.** The action uses only:
   - `@actions/core` (GitHub-maintained, first-party)
   - `@actions/github` (GitHub-maintained, first-party)
   - `@actions/exec` (GitHub-maintained, first-party)
   - `uuid` (for GUID generation, widely audited)
   - Zero other runtime dependencies. All HTTP calls use Node.js built-in `fetch`.

2. **Pinned dependencies.** `package-lock.json` is committed. All dependencies are locked to exact versions.

3. **Dependabot enabled.** The repository has a `.github/dependabot.yml` that monitors `npm` dependencies for security advisories.

4. **No post-install scripts.** The `package.json` does not define `postinstall` or `prepare` hooks that run arbitrary code on `npm install`.

5. **OSSF Scorecard alignment.** The repository is structured to score well on OpenSSF Scorecard:
   - Actions in CI workflows are pinned by commit SHA, not tags
   - `GITHUB_TOKEN` permissions are set to read-only at the workflow level, with write permissions granted only at the job level where needed
   - Branch protection enforces PR reviews before merge

### 18.5 GitHub Marketplace Readiness

| Requirement | Status |
|------------|--------|
| Public repository | Required |
| `action.yml` at repository root | yes |
| Single action per repository (no workflow files in root) | Yes |
| Unique action name on Marketplace | Must verify at publish time |
| Primary category selected | `Security` |
| Version tag (semver) | `v1.0.0` |
| Two-factor authentication on publishing account | Required |
| GitHub Marketplace Developer Agreement accepted | Required |
| Verified creator badge | Apply via `partnerships@github.com` (post-publish) |

**`action.yml` branding (recommended for Marketplace listing):**
```yaml
branding:
  icon: 'shield'
  color: 'blue'
```

### 18.6 Privacy Review Checklist

For internal Microsoft or enterprise compliance review, the action must document:

| Question | Answer |
|----------|--------|
| What PII does the action process? | Source code content from PRs/files. May contain incidental PII (names, emails, credentials in code). |
| Where is PII transmitted? | Microsoft Graph APIs only (`graph.microsoft.com`), over TLS 1.2+. |
| Is PII stored at rest? | No. Content exists in-memory during the action run only. No disk writes, no caching. |
| Who controls the data? | The customer. They own the Azure AD tenant, the GitHub repo, and the Purview policies. The action is a conduit. |
| What data minimization is applied? | Content Activity (audit path) sends only metadata, never content bodies. Content chunks respect configurable size limits. |
| Can the action be run without sending content? | Yes. In audit-only mode (no user context or no applicable scopes), only metadata is sent. |
| What happens if content contains secrets? | Content is sent to Purview for DLP evaluation -- this is the intended behavior. Purview's Sensitive Information Types (SITs) may detect and flag the secrets. The action itself does not inspect content. |
| Is there a data processing agreement? | The customer's existing Microsoft Graph / Purview data processing terms apply. The action adds no separate data processing. |

### 18.7 Security Review Checklist

| Control | Implementation |
|---------|---------------|
| Credentials in secrets, never hardcoded | All auth inputs come from `secrets.*` in the workflow |
| Token masking | `core.setSecret()` for client secret and bearer token |
| No shell command injection | No `exec()` with interpolated user input; typed object builders for all API payloads |
| Content never logged at INFO | Content bodies only in DEBUG (truncated), tokens always masked |
| No local file writes | Action reads from GitHub; writes nothing to the workspace |
| HTTPS-only outbound | `login.microsoftonline.com` and `graph.microsoft.com`, both HTTPS |
| Dependency supply chain | Minimal deps, all GitHub-first-party for toolkit; `package-lock.json` committed; Dependabot enabled |
| Linting for security | ESLint with `eslint-plugin-security` to catch `eval()`, `child_process`, `fs.writeFile` anti-patterns |
| No `eval()`, `Function()`, or dynamic code execution | Static analysis enforced |
| Branch protection on the action repo | Required PR reviews, required status checks (tests + lint) before merge |

---

## 19. Open Questions / Future Improvements

1. **Batch processing**: The SDK supports `processContentAsync` batch endpoint for processing multiple items in one call. Should the action batch all chunks into a single request or keep per-chunk calls?
2. **PR comment reporting**: Should the action post a PR comment with scan results? What format?
3. **Caching**: The SDK caches protection scopes aggressively. In a stateless GitHub Action, there's no cross-run cache. Should we use GitHub Actions cache for protection scope results?
4. **Sensitivity labels**: The SDK supports fetching sensitivity labels. Should the action expose label information in its output?
5. **File vs text detection**: Should we auto-detect whether content is text or binary and use `processFileMetadata` vs `processConversationMetadata` accordingly?
6. **Async processing polling**: When Process Content returns 202 (queued), should the action poll for results or just report that content was submitted?
7. **GitHub App auth**: Should we support GitHub App authentication in addition to PAT/GITHUB_TOKEN for collecting repository content?
