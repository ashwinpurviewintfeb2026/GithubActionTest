# Purview Data Security GitHub Action - Implementation Analysis

## Design Constraints

Before going into the build phases, these cross-cutting constraints govern every implementation decision:

1. **90%+ unit testability.** Every module except `main.ts` (the composition root, ~30 lines) must be unit testable without network access, GitHub runner, or Azure credentials. This is enforced via Jest coverage thresholds in CI.

2. **Dependency injection at all boundaries.** No module directly imports `@actions/core`, `@actions/github`, or global `fetch`. All external dependencies are injected. `main.ts` is the single composition root that wires real implementations.

3. **Interfaces over concrete types.** API clients, the graph HTTP layer, the logger, and the GitHub content collector all have interface contracts. The orchestrator depends only on interfaces. Tests inject fakes.

4. **No data persistence.** Nothing written to disk. No caching between runs. Content exists in memory only.

5. **Marketplace-ready from day one.** `action.yml` branding, public repo structure, single action per repo, Dependabot, CI with coverage gates, ESLint with security plugin.

6. **Pass privacy/security review.** Secret masking for tokens and credentials, no content in INFO logs, HTTPS-only outbound, input validation on every field, no shell command injection vectors, no `eval()`.

---

## Build Order & Rationale

This document captures the step-by-step implementation plan as analyzed by a principal engineer, ordered by dependencies -- foundations first, hardest-to-validate pieces early, glue last.

---

## Phase 0: Project Scaffolding

**What:** Initialize the TypeScript project with the GitHub Actions toolchain, CI, linting, and security infrastructure.

**Steps:**
1. `npm init` in `d:\GithubActionPurview`
2. Install core dependencies: `@actions/core`, `@actions/github`, `@actions/exec` (GitHub Actions toolkit), `uuid` (GUID generation)
3. Install dev dependencies: `typescript`, `@vercel/ncc` (to bundle into single `dist/index.js` -- required for JS GitHub Actions), `jest` + `ts-jest`, `@types/node`, `@types/uuid`, `eslint` + `@typescript-eslint/parser` + `eslint-plugin-security`
4. Create `tsconfig.json` targeting ES2022/Node18 (current GitHub runner baseline)
5. Create `action.yml` with all inputs/outputs from spec sections 4-5, including branding:
   ```yaml
   branding:
     icon: 'shield'
     color: 'blue'
   ```
6. Set up `package.json` scripts: `build`, `test`, `lint`, `package` (ncc bundle)
7. Create `jest.config.ts` with coverage thresholds:
   ```
   lines: 90, functions: 90, branches: 85, statements: 90
   ```
8. Create `.eslintrc.json` with `eslint-plugin-security` -- bans `eval()`, `child_process`, `fs.writeFile` patterns
9. Create `.github/dependabot.yml` for npm dependency monitoring
10. Create `.github/workflows/ci.yml`:
    - Lint (`npm run lint`)
    - Test with coverage gate (`npm test -- --coverage`)
    - Build (`npm run build`)
    - Package (`npm run package`)
    - Pin all actions by commit SHA (OSSF Scorecard compliance)
    - Set `permissions: contents: read` at workflow level
11. Add `.gitignore` (node_modules, but NOT dist -- GitHub Actions requires dist committed)
12. Commit `package-lock.json` (supply chain pinning)

**Key decision:** GitHub Actions that run as `node20` need a single bundled JS file. `@vercel/ncc` is the standard tool for this. No Docker container needed -- this keeps startup fast.

**Marketplace note:** `action.yml` must be at the repo root. The repo must contain exactly one action. No `.github/workflows/` files should define reusable workflows that conflict with the action definition. The CI workflow is for the repo's own development, which is fine.

**Risk:** None. This is mechanical.

---

## Phase 1: TypeScript Models (Interfaces) + Logger + API Interfaces

**What:** Define all the TypeScript interfaces that mirror the Graph API request/response shapes, the Logger abstraction, and the API client interface contracts. This is the foundation everything else types against.

**Build order within this phase:**

### 1a. `src/logging/logger.ts` -- Logger interface and `@actions/core` adapter

The Logger interface is defined here (not in `@actions/core` directly):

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

Plus a `CoreLogger` class that implements `Logger` by delegating to `@actions/core` methods. And a `NullLogger` / `TestLogger` export for tests.

**Testability:** The `CoreLogger` adapter is ~15 lines. The interface itself is the contract all other modules depend on. Tests use a spy/mock `Logger`.

### 1b. `src/api/interfaces.ts` -- API client interfaces

Define the interfaces before any implementation:

```typescript
interface IGraphClient { ... }
interface IProtectionScopesClient { ... }
interface IProcessContentClient { ... }
interface IContentActivityClient { ... }
interface ITokenProvider { ... }
interface IContentCollector { ... }
```

These go in a dedicated file so implementations and consumers import only the interface, not each other.

### 1c. `src/models/common.ts` -- Shared types used across all three APIs

- `PolicyLocation` (union of `PolicyLocationApplication | PolicyLocationDomain | PolicyLocationUrl`)
- `ActivityMetadata`, `DeviceMetadata`, `IntegratedAppMetadata`, `ProtectedAppMetadata`
- `ContentBase` (union of `TextContent | BinaryContent`)
- `ProcessContentMetadataBase`, `ProcessConversationMetadata`, `ProcessFileMetadata`
- `ContentToProcess` (the wrapper that contains entries + metadata)

### 2. `src/models/protectionScopes.ts` -- Protection Scopes specific

- `ProtectionScopesComputeRequest` (activities, locations, integratedAppMetadata, deviceMetadata, pivotOn)
- `PolicyUserScope`, `PolicyTenantScope` (response items with activities, executionMode, locations, policyActions)
- `ProtectionScopesComputeResponse` (value array + ETag from header)

### 3. `src/models/processContent.ts` -- Process Content specific

- `ProcessContentRequestBody` (wraps `contentToProcess`)
- `ProcessContentResponse` (protectionScopeState, policyActions, processingErrors)
- `DlpAction`, `RestrictAccessAction`, `BlockAccessAction` (policy action union types)

### 4. `src/models/contentActivity.ts` -- Content Activity specific

- `ContentActivityRequest` (wraps `contentToProcess` without content.data)
- `ContentActivityResponse` (id, userId, scopeIdentifier, contentMetadata)

**Why first:** Every other module imports these. Getting them wrong means refactoring every consumer. The Graph API docs give exact JSON shapes -- the interfaces should be a 1:1 translation. The DCS SDK C# models confirm the exact field names and optionality (nullable vs required).

**Gotcha to watch:** OData type discriminators (`@odata.type`) are critical. The Graph API uses them for polymorphic deserialization. Every `PolicyLocation` and `ContentBase` variant must include the `@odata.type` field. The API docs use both `"microsoft.graph.textContent"` (no hash) and `"#microsoft.graph.textContent"` (with hash) -- need to verify which the v1.0 endpoint actually expects. The public doc examples show both styles. Default to the hash-prefixed form (`#microsoft.graph.processConversationMetadata`) since that's what the v1.0 examples use most consistently.

---

## Phase 2: Constants, Utilities & Input Validation

**What:** `src/utils/constants.ts`, `src/utils/userResolver.ts`, and `src/utils/inputValidator.ts`

### `constants.ts`

Directly from spec section 11. Guest user ID, API paths, OData types, enums. Straightforward copy.

### `inputValidator.ts`

All action inputs are validated before any business logic runs. This module is a collection of pure validation functions:

```typescript
validateGuid(value: string): string            // throws on invalid GUID format
validateEnum(value: string, allowed: string[]): string  // throws on invalid
validateRange(value: number, min: number, max: number): number
validateJsonMap(value: string): Record<string, string>
validateFilePatterns(value: string): string     // rejects path traversal (..)
```

Every validation function is pure (input -> output or throw) and trivially unit testable. The spec (section 18.3) defines the exact regex patterns and allowed values for each input.

**Security note:** `file-patterns` is sanitized to prevent path traversal (`..` segments). No input is ever interpolated into shell commands.

### `userResolver.ts`

Takes the three possible user context sources and resolves to an Azure AD userId or null:
- Priority: explicit `user-id` input > `github-to-azure-user-map` lookup by `github.context.actor` > null (guest)
- Must validate GUID format if provided (calls `validateGuid`)
- Must parse the JSON map safely if provided (calls `validateJsonMap`)

**Risk:** The user mapping is the weakest link in the design. In practice, most GitHub Actions won't have a mapping file. The action will frequently run in guest/audit-only mode unless the caller explicitly provides a `user-id`. This is acceptable for v1 -- the audit trail still gets created.

---

## Phase 3: Auth Module

**What:** `src/auth/graphAuth.ts`

**Steps:**
1. Define a `TokenProvider` interface: `acquireToken(): Promise<string>`. The orchestrator and API clients depend on this interface, not the concrete implementation.
2. Implement `ClientCredentialsTokenProvider` that takes `tenantId`, `clientId`, `clientSecret`, and an injectable `fetch` function.
3. Use raw HTTPS POST to the Azure AD v2.0 token endpoint -- no heavy SDK dependency needed
4. Parse the JSON response for `access_token` and `expires_in`
5. Store token + expiry so we can skip re-auth within the same action run (tokens are typically valid ~60 min, action runs are typically < 10 min). Check expiry before returning cached token and refresh if needed.
6. Surface clear error messages for common failures: wrong tenant, wrong client ID, secret expired, missing permissions

**Secret masking (security requirement):** The `main.ts` composition root calls `core.setSecret(clientSecret)` immediately after reading the input, before passing it to `ClientCredentialsTokenProvider`. After token acquisition, `core.setSecret(accessToken)` is called. This ensures the runner masks these values in all subsequent log output. The `TokenProvider` itself does NOT import `@actions/core` -- masking happens at the boundary.

**Dependency decision:** Do NOT use `@azure/identity` here. It's a 15MB package with many transitive dependencies. For a GitHub Action that just needs a single client credentials token, a direct HTTP call is ~30 lines and bundles to almost nothing. The DCS SDK's `AuthTokenRetrieverCreator` supports 7 auth flows -- we only need one. Keep it simple.

**Testability:** Inject `fetch` function. Mock returns a token response JSON. Test error paths (401, network failure, malformed response). Test token caching (second call returns cached, call after expiry refreshes).

---

## Phase 4: Graph HTTP Client

**What:** `src/api/graphClient.ts` -- implements `IGraphClient` interface.

A thin wrapper over an injectable `fetch` function that:
1. Sets `Authorization: Bearer {token}` on every request (token comes from `ITokenProvider`)
2. Sets `Content-Type: application/json`
3. Handles optional headers (ETag/If-None-Match)
4. Implements retry with exponential backoff (3 retries, 1s/2s/4s delays) for 429 (throttled) and 5xx responses
5. Parses JSON responses and extracts headers (ETag, client-request-id, Location)
6. Throws typed errors for 401, 403, 402, 404

**Logging (security-aware):**
- `logger.debug()`: Full request URL, HTTP method, response status code, response headers. Request body logged with content fields truncated to 100 chars max.
- `logger.info()`: No request/response details at this layer (left to callers).
- NEVER log the `Authorization` header value or full request bodies containing user content.

**Testability:** Constructor takes `(tokenProvider: ITokenProvider, logger: Logger, fetchFn: typeof fetch)`. In tests, all three are mocks. Test retry logic by having `fetchFn` return 429 then 200. Test header extraction by returning mock `Headers` objects.

**Why a separate client:** All three API modules (protection scopes, process content, content activity) need the same auth header injection, retry logic, and error handling. The DCS SDK has `GraphClient` for the same reason.

**Critical:** The Graph API returns `ETag` on protection scopes responses and expects `If-None-Match` on process content requests. The client must expose response headers to callers, not just the body.

---

## Phase 5: API Client Modules (The Three Pillars)

Build these in dependency order -- protection scopes first (it's called first in the workflow), then process content (depends on scopes result), then content activity (the fallback).

### 5a. `src/api/protectionScopes.ts`

**Responsibilities:**
- Build the compute request body from action inputs (activities, locations, app metadata)
- Call `POST /users/{userId}/dataSecurityAndGovernance/protectionScopes/compute`
- Parse the response `value` array into `PolicyUserScope[]`
- Extract and return the `ETag` response header
- Determine `areAnyScopesApplicable` (value.length > 0)

**Edge cases from the DCS SDK analysis:**
- 402 (Payment Required) -- tenant doesn't have the right license. Must handle gracefully, fall through to audit.
- Empty response body with 200 OK -- treat as no scopes applicable.
- The SDK also calls a tenant-level endpoint (`POST /security/dataSecurityAndGovernance/protectionScopes/compute`). For v1, we only need the user-scoped call since we have a user ID. The tenant endpoint would be for a future "scan all files" mode without user context (but we'd skip scopes entirely in that case per the spec).

### 5b. `src/api/processContent.ts`

**Responsibilities:**
- Build the process content request body from a `ContentChunk` + action inputs
- Call `POST /users/{userId}/dataSecurityAndGovernance/processContent`
- Include `If-None-Match: {etag}` header from the protection scopes response
- Parse the response for `policyActions` and `protectionScopeState`
- Implement the `shouldBlock()` logic: iterate `policyActions`, return true if any action is `blockAccess` or `restrictAccess` with `restrictionAction: "block"`

**Critical detail:** The content entry requires a unique `identifier` (GUID) per chunk. The `correlationId` is shared across chunks of the same source. The `sequenceNumber` orders them. These must be generated correctly.

**202 handling:** If the API returns 202 Accepted, the content was queued for async backend processing. There's no inline result. The action should log this and treat it as "allowed" (no block instruction received). The `Location` header in a 202 response points to a polling URL, but polling would make the action unbounded in duration -- not appropriate for v1.

### 5c. `src/api/contentActivity.ts`

**Responsibilities:**
- Build the content activity request body (same structure as process content, but WITHOUT `content.data`)
- Call `POST /users/{userId}/dataSecurityAndGovernance/activities/contentActivities`
- For guest mode, use the hardcoded guest user ID `335399cc-d1eb-4376-94ad-95bde25bca87`
- Return the activity ID for correlation

**Key difference from process content:** The `contentEntries[].content` field is omitted. Only metadata is sent. This is the audit-only path -- Purview logs that this content was seen, but doesn't evaluate it against DLP policies.

---

## Phase 6: Content Collection & Chunking

### 6a. `src/content/collector.ts`

**What:** Extract content from the GitHub event context.

**Content source strategies:**

| Source | How | Uses |
|--------|-----|------|
| `pr-diff` | `@actions/github` to call `pulls.listFiles` + `pulls.get` for diff | `github.context.payload.pull_request.number` |
| `push-diff` | `git diff HEAD~1` via `@actions/exec`, or GitHub compare API | `github.context.payload.before` / `after` |
| `files` | Read files matching glob patterns from checked-out workspace | `fs.readFileSync` + glob matching |
| `custom` | Use the literal `custom-content` input | Direct string |

**Complexity here:** `pr-diff` is the most common use case. The GitHub API returns file patches (unified diff format), not full file content. We need to decide: scan the diff (changes only) or scan the full file content? The diff is more useful for catching newly introduced sensitive data. Full file content catches pre-existing issues but could be noisy.

**Recommendation for v1:** Scan the **diff patches** (additions only, strip the `+` prefix). This focuses on what's being introduced. Add a future input to toggle between diff-only and full-file modes.

### 6b. `src/content/chunker.ts`

**What:** Split content into chunks respecting the configurable size limit.

**Steps:**
1. Measure content in bytes (UTF-8 encoded)
2. If under `chunkSizeKB * 1024`, return as a single chunk
3. Otherwise, split at byte boundaries while respecting UTF-8 multi-byte character boundaries (don't split in the middle of a character)
4. Assign shared `correlationId` (UUID v4), sequential `sequenceNumber`, and per-chunk `identifier` (UUID v4)
5. Mark `isTruncated` on intermediate chunks

**Risk:** The spec says 4KB default. That's quite small. A typical PR diff for a meaningful change is 10-50KB. A 50KB diff at 4KB chunks = ~13 API calls. Each is a separate HTTP round-trip. That could take 5-15 seconds. May want to default to a larger chunk size or batch. But this is a tuning issue, not a correctness issue.

---

## Phase 7: The Orchestrator

**What:** `src/orchestrator.ts` -- the core logic that ties everything together.

This is the TypeScript equivalent of `ScopedProcessingHandler.PSPCAsync()`. The pseudocode in spec section 9 is close to final.

**Constructor signature (DI):**
```typescript
constructor(
  protectionScopes: IProtectionScopesClient,
  processContent: IProcessContentClient,
  contentActivity: IContentActivityClient,
  logger: Logger
)
```

No direct dependency on `@actions/core`, `fetch`, or any concrete implementation. Fully mock-injectable for tests.

**Logging structure:** The orchestrator uses `logger.startGroup()` / `logger.endGroup()` to create collapsible log sections per the spec section 16.2 pattern: Authentication, Protection Scopes, Process Content (N chunks), Results.

The implementation concerns are:

### 7.1 Sequential chunk processing

Process chunks serially, not in parallel. The DCS SDK processes serially within a scope context. Parallel would risk rate-limiting and makes error handling harder.

### 7.2 Short-circuit on block

Once any chunk returns a block action, we could skip remaining chunks (the content is already flagged). But we should still audit remaining chunks. Decision: continue processing all chunks so the audit trail is complete, but track the "worst" action seen.

### 7.3 Scope state refresh

If `protectionScopeState: "modified"` comes back from process content, re-call protection scopes compute before the next chunk. This is rare but must be handled. The DCS SDK does this via cache invalidation.

### 7.4 Error accumulation

Don't fail on the first error. Collect errors from all chunks. Only fail the action at the end if `fail-on-block` is true and a block was observed, or if a critical error (auth failure, total API unreachability) occurs.

### 7.5 Correlation ID propagation

Generate one `correlationId` per action run. Pass it through all API calls. Include it in the action output so users can look up the full trace in Purview.

---

## Phase 8: Entry Point & Reporting

### 8a. `src/main.ts` -- The Composition Root

**What:** The ONLY file that imports `@actions/core`, `@actions/github`, and wires real dependencies. Intentionally thin (~30 lines). NOT unit tested -- covered by E2E only.

1. Read all inputs via `core.getInput()` / `core.getBooleanInput()`
2. **Immediately mask secrets:** `core.setSecret(clientSecret)`
3. Validate all inputs via `inputValidator` functions (fail fast with clear error messages)
4. Wire dependencies:
   - `CoreLogger` -> `Logger` interface
   - `ClientCredentialsTokenProvider` -> `ITokenProvider`
   - `GraphClient(tokenProvider, logger, fetch)` -> `IGraphClient`
   - `ProtectionScopesClient(graphClient, logger)` -> `IProtectionScopesClient`
   - `ProcessContentClient(graphClient, logger)` -> `IProcessContentClient`
   - `ContentActivityClient(graphClient, logger)` -> `IContentActivityClient`
   - `GitHubContentCollector(github.getOctokit(), logger)` -> `IContentCollector`
   - `Orchestrator(scopes, process, activity, logger)` -> business logic
5. **Mask token after acquisition:** `core.setSecret(token)` in the token callback
6. Call the orchestrator
7. Set outputs via `core.setOutput()`
8. Call reporter for Job Summary
9. If `fail-on-block` is true and result is `"blocked"`, call `core.setFailed()`
10. Wrap everything in try/catch; call `core.setFailed()` on unhandled errors

### 8b. `src/reporting/reporter.ts` -- Job Summary + Outputs

**What:** Format results for GitHub Action output and Job Summary panel.

1. Set the 5 outputs defined in the spec via an injected `OutputSetter` interface (wraps `core.setOutput` in production, spy in tests)
2. Write a Job Summary using `core.summary` API:
   - Heading: "Purview Data Security Scan"
   - Table: Action Taken, Scopes Applicable, Chunks Processed, Chunks Blocked, Correlation ID
   - If blocked: add a warning notice with details
3. Log a final summary line via `logger.notice()`

**Testability:** The reporter receives a `Logger` and an `OutputSetter` interface. Tests inject mocks and assert that the correct outputs were set and the correct summary markdown was generated. No dependency on `@actions/core` at test time.

---

## Phase 9: Testing

### 9.1 Coverage Enforcement

Jest is configured with strict coverage thresholds that block CI if not met:
```
lines: 90%, functions: 90%, branches: 85%, statements: 90%
```

`main.ts` is excluded from coverage (it's the DI composition root, ~30 lines, tested only via E2E).

### 9.2 Layer 1 -- Unit tests (no network, no runner)

Every test in this layer runs in < 1 second total. No mocked HTTP, no mocked GitHub context. Pure input/output.

- `chunker.test.ts`: Verify chunking at boundaries, UTF-8 safety, single-chunk pass-through, empty content, exact boundary content
- `userResolver.test.ts`: Verify all three resolution paths (explicit, map, null), invalid GUID handling, malformed JSON map
- `inputValidator.test.ts`: Valid/invalid GUIDs, enum validation, range checks, path traversal rejection
- `constants.test.ts`: Sanity check that enums match expected API strings
- `logger.test.ts`: Verify `CoreLogger` delegates to the correct `core.*` methods
- Model serialization tests: Build a request object, `JSON.stringify()` it, verify it matches the expected Graph API JSON shape from the docs. This catches `@odata.type` format issues early.

### 9.2 Layer 2 -- API client tests (mocked HTTP)

- Mock the `IGraphClient` interface for each API client test
- Test protection scopes with: scopes applicable, no scopes, 402, 500, empty body with 200
- Test process content with: 200 + block action, 200 + allow, 202 accepted, scope modified, processing errors
- Test content activity with: 201 success, 500 failure (best-effort, no throw)
- Test graph client with: retry on 429/5xx, header extraction (ETag, client-request-id), typed errors for 401/403/402
- Verify that the graph client NEVER includes `Authorization` header value in debug logs

### 9.3 Layer 3 -- Orchestrator integration tests (mocked API clients)

- Full workflow: user + scopes applicable + block
- Full workflow: user + scopes applicable + allow
- Full workflow: user + no scopes -> audit
- Full workflow: no user -> guest audit
- Multi-chunk: 3 chunks, second one triggers block, verify all chunks still processed
- Scope refresh: process content returns "modified" mid-run
- Error accumulation: one chunk fails with network error, others succeed
- Verify logger was called with correct groups and log levels
- Verify content data is NOT passed to the content activity client (audit path)

### 9.4 Layer 4 -- E2E (manual or CI-with-secrets, requires real Azure tenant)

- Run the action in a test GitHub repo with real Azure credentials stored as secrets
- Verify Purview dashboard shows the content activity / audit record
- Verify block actions actually fail the PR check
- Verify Job Summary renders correctly in the GitHub UI
- Verify `ACTIONS_STEP_DEBUG=true` produces detailed debug output without leaking tokens

### 9.5 Security-Specific Tests

These tests explicitly verify the security properties of the action:

- **Secret masking test:** Verify that if a mock logger receives the client secret or token value, it is masked (the integration with `core.setSecret` is verified, not the runner masking itself)
- **Content stripping test:** Verify that the content activity request builder produces a body with NO `content.data` field
- **Input validation fuzz tests:** Verify that GUIDs with SQL injection payloads, XSS payloads, and shell metacharacters are all rejected by the validator
- **No outbound calls test:** Verify that the orchestrator, when given fake API clients, makes zero real HTTP calls (no leaked `fetch` references)

---

## Phase 10: Build, Package & Marketplace Publish

### 10.1 Build Pipeline

1. `npm run lint` -> ESLint with `eslint-plugin-security` checks. Fails on `eval()`, `child_process`, `fs.writeFile` patterns.
2. `npm run test` -> Jest with `--coverage`. Fails if below 90% lines/functions/statements or 85% branches.
3. `npm run build` -> `tsc` compiles TypeScript to JavaScript in `lib/`.
4. `npm run package` -> `ncc build src/main.ts -o dist` bundles everything into `dist/index.js`. This is what the GitHub runner executes.
5. Commit `dist/index.js` to the repo (GitHub Actions requirement for JS actions).

### 10.2 CI Workflow (`.github/workflows/ci.yml`)

```yaml
name: CI
on: [push, pull_request]
permissions:
  contents: read  # OSSF Scorecard: read-only at top level
jobs:
  build:
    runs-on: ubuntu-latest
    permissions:
      contents: read
    steps:
      - uses: actions/checkout@<commit-sha>    # Pinned by SHA, not tag
      - uses: actions/setup-node@<commit-sha>
        with:
          node-version: 20
      - run: npm ci                             # Clean install from lockfile
      - run: npm run lint
      - run: npm test -- --coverage
      - run: npm run build
      - run: npm run package
      - name: Verify dist/ is up to date
        run: |
          git diff --exit-code dist/
```

### 10.3 Marketplace Publishing Checklist

| Step | Action |
|------|--------|
| 1 | Ensure repo is public |
| 2 | Verify `action.yml` has `name`, `description`, `inputs`, `outputs`, `runs`, `branding` |
| 3 | Ensure no duplicate action name on Marketplace |
| 4 | Accept GitHub Marketplace Developer Agreement |
| 5 | Enable 2FA on publishing account |
| 6 | Create a GitHub Release with semver tag (`v1.0.0`) |
| 7 | Check "Publish this Action to the GitHub Marketplace" during release creation |
| 8 | Select Primary Category: `Security` |
| 9 | Optional: Select Secondary Category: `Code quality` |
| 10 | Post-publish: Apply for Verified Creator badge via `partnerships@github.com` |

### 10.4 Repository Hygiene for Compliance

| Item | File / Setting |
|------|----------------|
| License | `LICENSE` (MIT recommended for open marketplace actions) |
| Security policy | `SECURITY.md` (vulnerability reporting instructions) |
| Code of conduct | `CODE_OF_CONDUCT.md` (standard Contributor Covenant) |
| Dependabot | `.github/dependabot.yml` (npm ecosystem, weekly schedule) |
| Branch protection | Require PR reviews, require status checks (lint + test), no force push to main |
| CODEOWNERS | `.github/CODEOWNERS` for workflow file changes |

---

## Dependency Graph (What Blocks What)

```
Phase 0 (scaffolding + CI + lint + dependabot)
  └─> Phase 1 (models + Logger interface + API interfaces)
       └─> Phase 2 (constants + input validator + user resolver)
       └─> Phase 3 (auth with injectable fetch + secret masking at boundary)
            └─> Phase 4 (graph client with injectable fetch + security-aware logging)
                 ├─> Phase 5a (protection scopes API, implements IProtectionScopesClient)
                 ├─> Phase 5b (process content API, implements IProcessContentClient)
                 └─> Phase 5c (content activity API, implements IContentActivityClient)
                      └─> Phase 7 (orchestrator, depends on interfaces only)
  └─> Phase 6a (content collector, implements IContentCollector)  [independent, can parallel with 3-5]
  └─> Phase 6b (chunker, pure function)                           [independent, can parallel with 3-5]
       └─> Phase 7 (orchestrator)  [needs collector + chunker + API interfaces]
            └─> Phase 8 (main.ts composition root + reporter with Job Summary)
                 └─> Phase 9 (testing: 4 layers + security tests, coverage gate)
                      └─> Phase 10 (lint + build + package + marketplace publish)
```

**Parallelizable work:** Phases 3-5 and Phase 6 are independent trees. The auth/API path and the content collection path can be built concurrently. They converge at Phase 7 (orchestrator).

---

## Risk Areas

### 1. ETag plumbing is easy to get wrong

The protection scopes response returns an `ETag` header (not in the body). The process content request must send it as `If-None-Match`. If this wiring is broken, the `protectionScopeState: "modified"` signal won't work, and stale scope evaluations could occur. Test this specifically.

### 2. Content Activity body shape differs subtly from Process Content

The content entries omit `content.data` for audit. If we accidentally send content data to the audit endpoint, it'll either fail or waste bandwidth. Need a builder/factory that strips content for the audit path.

### 3. GitHub API rate limits for PR diff collection

Large PRs with 100+ files could hit GitHub's API pagination. The `listFiles` endpoint returns max 3000 files per PR and pages at 30. Must paginate properly.

### 4. The `@odata.type` prefix inconsistency

Some Graph v1.0 examples use `"microsoft.graph.textContent"`, others use `"#microsoft.graph.textContent"`. Getting this wrong means a 400 Bad Request. Test against the real endpoint early in development (a smoke test, not full E2E) to lock down the exact format.

### 5. Token lifetime vs action duration

Client credentials tokens are valid ~60-75 minutes. GitHub Actions time out at 6 hours by default. For a normal run (< 10 min), no issue. For scanning a massive repo with thousands of chunks, the token could expire mid-run. The auth module should check expiry before each API call and refresh if needed.

### 6. Guest user ID validity

The GUID `335399cc-d1eb-4376-94ad-95bde25bca87` is a well-known constant in the DCS codebase. If this is specific to the DCS internal environment and not recognized by the public Graph API, content activity calls for guest users will 404. Need to validate this against the real API early.

### 7. Coverage threshold may block initial development

The 90% coverage gate is enforced in CI from the start. This means every new file must have corresponding tests before it can merge. This is intentional friction -- it prevents "I'll write tests later" debt. But during the initial build-out, it means writing tests in lockstep with implementation. Plan for this in task estimates.

### 8. Marketplace name collision

GitHub Marketplace requires unique action names. "purview-data-security-action" or similar could already be taken. Check early. The name in `action.yml` must not match any existing action, GitHub username, or organization name.

### 9. Privacy review may require data flow diagram

Enterprise compliance teams may request a formal data flow diagram showing exactly what data leaves the GitHub runner and where it goes. The spec (section 18.6) provides the Q&A answers, but a visual diagram showing `GitHub Runner -> login.microsoftonline.com (token only) -> graph.microsoft.com (content + metadata)` may need to be prepared separately.

---

## Walking Skeleton (v0.1 -- Shortest Path to E2E)

If we want to get something running end-to-end in the shortest path, while still meeting the testability and security constraints:

1. Scaffolding + `action.yml` + `jest.config.ts` with coverage thresholds + `.eslintrc.json`
2. Logger interface + NullLogger for tests
3. API interfaces (empty contracts)
4. Auth (client credentials, injectable fetch) + **unit tests with mocked fetch**
5. Graph client (minimal, no retry, injectable fetch) + **unit tests**
6. Process Content API client only (skip protection scopes and content activity) + **unit tests with mocked IGraphClient**
7. Hardcoded text content instead of GitHub content collection
8. No chunking
9. Thin orchestrator that just calls process content + **unit tests with mocked IProcessContentClient**
10. `main.ts` composition root wiring + `core.setSecret()` masking
11. `npm run lint` + `npm test -- --coverage` passing before first merge

This gives us: a working auth -> process content -> get result loop, running against a real Azure tenant via E2E, with full unit test coverage of all modules, secret masking, and lint passing. Layer on protection scopes, content activity, content collection, and chunking incrementally from there.
