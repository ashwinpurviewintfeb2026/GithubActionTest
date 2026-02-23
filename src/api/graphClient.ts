/**
 * Graph HTTP client with retry, header extraction, and security-aware logging.
 * Implements IGraphClient interface.
 */
import { IGraphClient, ITokenProvider, GraphResponse } from './interfaces';
import { Logger } from '../logging/logger';
import { RETRY_CONFIG } from '../utils/constants';

export type FetchFn = (url: string, init: RequestInit) => Promise<Response>;

export class GraphClient implements IGraphClient {
  constructor(
    private readonly tokenProvider: ITokenProvider,
    private readonly logger: Logger,
    private readonly fetchFn: FetchFn,
  ) {}

  async post<T>(
    url: string,
    body: unknown,
    extraHeaders?: Record<string, string>,
  ): Promise<GraphResponse<T>> {
    const token = await this.tokenProvider.acquireToken();

    const headers: Record<string, string> = {
      Authorization: `Bearer ${token}`,
      'Content-Type': 'application/json',
      ...extraHeaders,
    };

    let lastError: Error | null = null;

    for (let attempt = 0; attempt <= RETRY_CONFIG.MAX_RETRIES; attempt++) {
      if (attempt > 0) {
        const delay = RETRY_CONFIG.BASE_DELAY_MS * Math.pow(2, attempt - 1);
        this.logger.debug(`Retry attempt ${attempt}/${RETRY_CONFIG.MAX_RETRIES} after ${delay}ms`);
        await this.sleep(delay);
      }

      this.logger.debug(`POST ${url} (attempt ${attempt + 1})`);

      let response: Response;
      try {
        response = await this.fetchFn(url, {
          method: 'POST',
          headers,
          body: JSON.stringify(body),
        });
      } catch (err: unknown) {
        const message = err instanceof Error ? err.message : String(err);
        lastError = new Error(`Network error calling ${url}: ${message}`);
        this.logger.debug(`Network error: ${message}`);
        if (attempt < RETRY_CONFIG.MAX_RETRIES) {
          continue;
        }
        throw lastError;
      }

      this.logger.debug(`Response: ${response.status} ${response.statusText}`);

      // Extract response headers
      const responseHeaders: Record<string, string> = {};
      response.headers.forEach((value, key) => {
        responseHeaders[key.toLowerCase()] = value;
      });

      // Check for retryable status codes
      if (
        (RETRY_CONFIG.RETRYABLE_STATUS_CODES as readonly number[]).includes(response.status) &&
        attempt < RETRY_CONFIG.MAX_RETRIES
      ) {
        this.logger.debug(`Retryable status ${response.status}`);
        lastError = new Error(`HTTP ${response.status} from ${url}`);
        continue;
      }

      // Handle non-retryable errors
      if (!response.ok && response.status !== 202 && response.status !== 204) {
        let errorBody = '';
        try {
          errorBody = await response.text();
        } catch {
          // ignore
        }

        const error = new GraphApiError(
          `Graph API error: ${response.status} ${response.statusText}`,
          response.status,
          errorBody,
          url,
        );

        if (response.status === 401) {
          throw new GraphApiError(
            `Authentication failed (401): Token may be expired or invalid`,
            401,
            errorBody,
            url,
          );
        }
        if (response.status === 403) {
          throw new GraphApiError(
            `Forbidden (403): Missing required Microsoft Graph permissions`,
            403,
            errorBody,
            url,
          );
        }
        if (response.status === 402) {
          throw new GraphApiError(
            `Payment Required (402): Tenant may not have the required Purview license`,
            402,
            errorBody,
            url,
          );
        }
        if (response.status === 404) {
          throw new GraphApiError(
            `Not Found (404): The requested resource does not exist`,
            404,
            errorBody,
            url,
          );
        }

        throw error;
      }

      // Handle 204 No Content
      if (response.status === 204) {
        return {
          body: {} as T,
          headers: responseHeaders,
          statusCode: 204,
        };
      }

      // Handle 202 Accepted
      if (response.status === 202) {
        return {
          body: {} as T,
          headers: responseHeaders,
          statusCode: 202,
        };
      }

      // Parse JSON body
      let responseBody: T;
      try {
        responseBody = (await response.json()) as T;
      } catch {
        throw new Error(`Failed to parse JSON response from ${url}`);
      }

      return {
        body: responseBody,
        headers: responseHeaders,
        statusCode: response.status,
      };
    }

    throw lastError ?? new Error(`All retries exhausted for ${url}`);
  }

  private sleep(ms: number): Promise<void> {
    return new Promise((resolve) => setTimeout(resolve, ms));
  }
}

/**
 * Typed error for Graph API failures.
 */
export class GraphApiError extends Error {
  constructor(
    message: string,
    public readonly statusCode: number,
    public readonly responseBody: string,
    public readonly url: string,
  ) {
    super(message);
    this.name = 'GraphApiError';
  }
}
