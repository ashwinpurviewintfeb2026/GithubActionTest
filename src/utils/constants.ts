/**
 * Constants used across the Purview Data Security GitHub Action.
 * Derived from the DCS SDK PurviewSDKConstants.
 */

/** Guest user ID used when no Azure AD user context is available */
export const GUEST_USER_ID = '335399cc-d1eb-4376-94ad-95bde25bca87';

/** Guest user display name */
export const GUEST_USER_NAME = 'Guest';

/** Graph API base URL */
export const GRAPH_BASE_URL = 'https://graph.microsoft.com/v1.0';

/** Azure AD token endpoint template */
export const TOKEN_ENDPOINT_TEMPLATE =
  'https://login.microsoftonline.com/{tenantId}/oauth2/v2.0/token';

/** Graph API scope for client credentials */
export const GRAPH_SCOPE = 'https://graph.microsoft.com/.default';

/** API path segments */
export const API_PATHS = {
  USERS: 'users',
  SECURITY: 'security',
  DATA_SECURITY: 'dataSecurityAndGovernance',
  PROTECTION_SCOPES_COMPUTE: 'protectionScopes/compute',
  PROCESS_CONTENT: 'processContent',
  ACTIVITIES: 'activities/contentActivities',
} as const;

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

/** Valid content source types */
export const VALID_CONTENT_SOURCES = [
  'pr-diff',
  'push-diff',
  'files',
  'custom',
] as const;

/** Valid app location types */
export const VALID_APP_LOCATION_TYPES = [
  'application',
  'domain',
  'url',
] as const;

/** Valid activity types */
export const VALID_ACTIVITY_TYPES = [
  'uploadText',
  'uploadFile',
  'downloadText',
  'downloadFile',
] as const;

/** Policy action types that indicate blocking */
export const BLOCK_ACTION_TYPES = [
  'blockAccess',
] as const;

/** Retry configuration */
export const RETRY_CONFIG = {
  MAX_RETRIES: 3,
  BASE_DELAY_MS: 1000,
  RETRYABLE_STATUS_CODES: [429, 500, 502, 503, 504],
} as const;

/** Build URL helper for Graph API endpoints */
export function buildUserUrl(userId: string, path: string): string {
  return `${GRAPH_BASE_URL}/${API_PATHS.USERS}/${userId}/${API_PATHS.DATA_SECURITY}/${path}`;
}

export function buildProtectionScopesUrl(userId: string): string {
  return buildUserUrl(userId, API_PATHS.PROTECTION_SCOPES_COMPUTE);
}

export function buildProcessContentUrl(userId: string): string {
  return buildUserUrl(userId, API_PATHS.PROCESS_CONTENT);
}

export function buildContentActivityUrl(userId: string): string {
  return buildUserUrl(userId, API_PATHS.ACTIVITIES);
}
