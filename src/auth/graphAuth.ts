/**
 * OAuth2 client credentials token provider for Microsoft Graph API.
 * Uses raw HTTP POST -- no @azure/identity dependency needed.
 */
import { ITokenProvider, SecretMasker } from '../api/interfaces';
import { Logger } from '../logging/logger';
import { TOKEN_ENDPOINT_TEMPLATE, GRAPH_SCOPE } from '../utils/constants';

export type FetchFn = (url: string, init: RequestInit) => Promise<Response>;

interface TokenResponse {
  access_token: string;
  expires_in: number;
  token_type: string;
}

export class ClientCredentialsTokenProvider implements ITokenProvider {
  private cachedToken: string | null = null;
  private tokenExpiry: number = 0;

  constructor(
    private readonly tenantId: string,
    private readonly clientId: string,
    private readonly clientSecret: string,
    private readonly logger: Logger,
    private readonly fetchFn: FetchFn,
    private readonly secretMasker?: SecretMasker,
  ) {}

  async acquireToken(): Promise<string> {
    // Return cached token if still valid (with 5-minute buffer)
    const now = Date.now();
    if (this.cachedToken && now < this.tokenExpiry - 5 * 60 * 1000) {
      this.logger.debug('Using cached token');
      return this.cachedToken;
    }

    const tokenUrl = TOKEN_ENDPOINT_TEMPLATE.replace('{tenantId}', this.tenantId);

    const body = new URLSearchParams({
      client_id: this.clientId,
      client_secret: this.clientSecret,
      scope: GRAPH_SCOPE,
      grant_type: 'client_credentials',
    });

    this.logger.debug(`Acquiring token from ${tokenUrl}`);

    let response: Response;
    try {
      response = await this.fetchFn(tokenUrl, {
        method: 'POST',
        headers: {
          'Content-Type': 'application/x-www-form-urlencoded',
        },
        body: body.toString(),
      });
    } catch (err: unknown) {
      const message = err instanceof Error ? err.message : String(err);
      throw new Error(`Network error during token acquisition: ${message}`, { cause: err });
    }

    if (!response.ok) {
      let errorBody = '';
      try {
        errorBody = await response.text();
      } catch {
        // ignore read errors
      }

      if (response.status === 401 || response.status === 403) {
        throw new Error(
          `Authentication failed (${response.status}): Check your tenant ID, client ID, and client secret. ${errorBody}`,
        );
      }

      throw new Error(
        `Token acquisition failed with status ${response.status}: ${errorBody}`,
      );
    }

    let tokenResponse: TokenResponse;
    try {
      tokenResponse = (await response.json()) as TokenResponse;
    } catch {
      throw new Error('Failed to parse token response as JSON');
    }

    if (!tokenResponse.access_token) {
      throw new Error('Token response missing access_token');
    }

    // Mask the token for secret protection
    if (this.secretMasker) {
      this.secretMasker(tokenResponse.access_token);
    }

    this.cachedToken = tokenResponse.access_token;
    this.tokenExpiry = now + tokenResponse.expires_in * 1000;

    this.logger.debug(`Token acquired (expires in ${tokenResponse.expires_in}s)`);

    return this.cachedToken;
  }
}
