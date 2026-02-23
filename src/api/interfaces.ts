import {
  ProtectionScopesComputeResponse,
  ProtectionScopesComputeRequest,
} from '../models/protectionScopes';
import {
  ProcessContentRequestBody,
  ProcessContentResponse,
} from '../models/processContent';
import {
  ContentActivityRequest,
  ContentActivityResponse,
} from '../models/contentActivity';

/**
 * Token provider interface for acquiring OAuth2 bearer tokens.
 */
export interface ITokenProvider {
  acquireToken(): Promise<string>;
}

/**
 * Callback to register acquired tokens for secret masking.
 */
export type SecretMasker = (secret: string) => void;

/**
 * Result wrapper for Graph API responses that includes headers.
 */
export interface GraphResponse<T> {
  body: T;
  headers: Record<string, string>;
  statusCode: number;
}

/**
 * Low-level HTTP client for Microsoft Graph API.
 */
export interface IGraphClient {
  post<T>(
    url: string,
    body: unknown,
    extraHeaders?: Record<string, string>,
  ): Promise<GraphResponse<T>>;
}

/**
 * Protection Scopes Compute API client.
 */
export interface IProtectionScopesClient {
  compute(
    userId: string,
    request: ProtectionScopesComputeRequest,
  ): Promise<ProtectionScopesComputeResponse>;
}

/**
 * Process Content API client.
 */
export interface IProcessContentClient {
  process(
    userId: string,
    request: ProcessContentRequestBody,
    etag?: string,
  ): Promise<ProcessContentResponse>;
}

/**
 * Content Activity (Audit) API client.
 */
export interface IContentActivityClient {
  create(
    userId: string,
    request: ContentActivityRequest,
  ): Promise<ContentActivityResponse>;
}

/**
 * Content collection result from GitHub.
 */
export interface CollectedContent {
  source: string;
  name: string;
  data: string;
}

/**
 * Content collector interface for extracting content from GitHub events.
 */
export interface IContentCollector {
  collect(
    contentSource: string,
    filePatterns: string,
    customContent: string,
  ): Promise<CollectedContent[]>;
}

/**
 * Output setter interface wrapping core.setOutput for testability.
 */
export interface IOutputSetter {
  setOutput(name: string, value: string): void;
}

/**
 * Summary writer interface wrapping core.summary for testability.
 */
export interface ISummaryWriter {
  addHeading(text: string): ISummaryWriter;
  addTable(rows: ({data: string; header: boolean} | string)[][]): ISummaryWriter;
  addRaw(text: string): ISummaryWriter;
  write(): Promise<void>;
}
