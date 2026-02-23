import { ClientCredentialsTokenProvider } from '../../src/auth/graphAuth';
import { TestLogger } from '../../src/logging/logger';

describe('ClientCredentialsTokenProvider', () => {
  const tenantId = '11111111-1111-1111-1111-111111111111';
  const clientId = '22222222-2222-2222-2222-222222222222';
  const clientSecret = 'test-secret';

  function createMockFetch(responseBody: object, status = 200) {
    return jest.fn().mockResolvedValue({
      ok: status >= 200 && status < 300,
      status,
      statusText: status === 200 ? 'OK' : 'Error',
      json: jest.fn().mockResolvedValue(responseBody),
      text: jest.fn().mockResolvedValue(JSON.stringify(responseBody)),
    });
  }

  it('acquires token successfully', async () => {
    const mockFetch = createMockFetch({
      access_token: 'test-token-123',
      expires_in: 3600,
      token_type: 'Bearer',
    });

    const logger = new TestLogger();
    const provider = new ClientCredentialsTokenProvider(
      tenantId, clientId, clientSecret, logger, mockFetch,
    );

    const token = await provider.acquireToken();
    expect(token).toBe('test-token-123');
    expect(mockFetch).toHaveBeenCalledTimes(1);

    const [url, init] = mockFetch.mock.calls[0];
    expect(url).toContain(tenantId);
    expect(url).toContain('oauth2/v2.0/token');
    expect(init.method).toBe('POST');
    expect(init.body).toContain('client_credentials');
  });

  it('returns cached token on second call', async () => {
    const mockFetch = createMockFetch({
      access_token: 'cached-token',
      expires_in: 3600,
      token_type: 'Bearer',
    });

    const logger = new TestLogger();
    const provider = new ClientCredentialsTokenProvider(
      tenantId, clientId, clientSecret, logger, mockFetch,
    );

    await provider.acquireToken();
    const secondToken = await provider.acquireToken();

    expect(secondToken).toBe('cached-token');
    expect(mockFetch).toHaveBeenCalledTimes(1); // Only one HTTP call
  });

  it('calls secretMasker with the token', async () => {
    const mockFetch = createMockFetch({
      access_token: 'secret-token',
      expires_in: 3600,
      token_type: 'Bearer',
    });
    const masker = jest.fn();

    const logger = new TestLogger();
    const provider = new ClientCredentialsTokenProvider(
      tenantId, clientId, clientSecret, logger, mockFetch, masker,
    );

    await provider.acquireToken();
    expect(masker).toHaveBeenCalledWith('secret-token');
  });

  it('throws on 401 auth failure', async () => {
    const mockFetch = createMockFetch(
      { error: 'invalid_client', error_description: 'Bad credentials' },
      401,
    );

    const logger = new TestLogger();
    const provider = new ClientCredentialsTokenProvider(
      tenantId, clientId, clientSecret, logger, mockFetch,
    );

    await expect(provider.acquireToken()).rejects.toThrow('Authentication failed');
  });

  it('throws on network error', async () => {
    const mockFetch = jest.fn().mockRejectedValue(new Error('ECONNREFUSED'));

    const logger = new TestLogger();
    const provider = new ClientCredentialsTokenProvider(
      tenantId, clientId, clientSecret, logger, mockFetch,
    );

    await expect(provider.acquireToken()).rejects.toThrow('Network error');
  });

  it('throws on missing access_token', async () => {
    const mockFetch = createMockFetch({ token_type: 'Bearer' });

    const logger = new TestLogger();
    const provider = new ClientCredentialsTokenProvider(
      tenantId, clientId, clientSecret, logger, mockFetch,
    );

    await expect(provider.acquireToken()).rejects.toThrow('missing access_token');
  });

  it('throws on malformed JSON response', async () => {
    const mockFetch = jest.fn().mockResolvedValue({
      ok: true,
      status: 200,
      json: jest.fn().mockRejectedValue(new Error('JSON parse error')),
    });

    const logger = new TestLogger();
    const provider = new ClientCredentialsTokenProvider(
      tenantId, clientId, clientSecret, logger, mockFetch,
    );

    await expect(provider.acquireToken()).rejects.toThrow('Failed to parse');
  });

  it('throws on 403 forbidden', async () => {
    const mockFetch = createMockFetch(
      { error: 'forbidden', error_description: 'Insufficient permissions' },
      403,
    );

    const logger = new TestLogger();
    const provider = new ClientCredentialsTokenProvider(
      tenantId, clientId, clientSecret, logger, mockFetch,
    );

    await expect(provider.acquireToken()).rejects.toThrow('Authentication failed');
  });

  it('throws generic error for non-auth failures', async () => {
    const mockFetch = createMockFetch(
      { error: 'server_error' },
      500,
    );

    const logger = new TestLogger();
    const provider = new ClientCredentialsTokenProvider(
      tenantId, clientId, clientSecret, logger, mockFetch,
    );

    await expect(provider.acquireToken()).rejects.toThrow('Token acquisition failed with status 500');
  });

  it('handles non-Error network exception', async () => {
    const mockFetch = jest.fn().mockRejectedValue('string error');

    const logger = new TestLogger();
    const provider = new ClientCredentialsTokenProvider(
      tenantId, clientId, clientSecret, logger, mockFetch,
    );

    await expect(provider.acquireToken()).rejects.toThrow('Network error');
  });
});
