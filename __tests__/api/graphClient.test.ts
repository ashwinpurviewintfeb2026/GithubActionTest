import { GraphClient, GraphApiError } from '../../src/api/graphClient';
import { TestLogger } from '../../src/logging/logger';
import { ITokenProvider } from '../../src/api/interfaces';

describe('GraphClient', () => {
  function createMockTokenProvider(): ITokenProvider {
    return { acquireToken: jest.fn().mockResolvedValue('mock-token') };
  }

  function createMockResponse(
    body: object,
    status = 200,
    headers: Record<string, string> = {},
  ) {
    const headerMap = new Map(Object.entries(headers));
    return {
      ok: status >= 200 && status < 300,
      status,
      statusText: status === 200 ? 'OK' : `Status ${status}`,
      json: jest.fn().mockResolvedValue(body),
      text: jest.fn().mockResolvedValue(JSON.stringify(body)),
      headers: {
        forEach: (cb: (value: string, key: string) => void) => {
          headerMap.forEach((v, k) => cb(v, k));
        },
      },
    };
  }

  it('makes a POST request with auth header', async () => {
    const tokenProvider = createMockTokenProvider();
    const logger = new TestLogger();
    const mockFetch = jest.fn().mockResolvedValue(
      createMockResponse({ result: 'ok' }),
    );

    const client = new GraphClient(tokenProvider, logger, mockFetch);
    const response = await client.post('https://graph.microsoft.com/test', {
      data: 'test',
    });

    expect(mockFetch).toHaveBeenCalledTimes(1);
    const [url, init] = mockFetch.mock.calls[0];
    expect(url).toBe('https://graph.microsoft.com/test');
    expect(init.method).toBe('POST');
    expect(init.headers.Authorization).toBe('Bearer mock-token');
    expect(init.headers['Content-Type']).toBe('application/json');
    expect(response.body).toEqual({ result: 'ok' });
    expect(response.statusCode).toBe(200);
  });

  it('includes extra headers', async () => {
    const tokenProvider = createMockTokenProvider();
    const logger = new TestLogger();
    const mockFetch = jest.fn().mockResolvedValue(
      createMockResponse({ result: 'ok' }),
    );

    const client = new GraphClient(tokenProvider, logger, mockFetch);
    await client.post('https://graph.microsoft.com/test', {}, {
      'If-None-Match': '"etag-123"',
    });

    const [, init] = mockFetch.mock.calls[0];
    expect(init.headers['If-None-Match']).toBe('"etag-123"');
  });

  it('extracts response headers', async () => {
    const tokenProvider = createMockTokenProvider();
    const logger = new TestLogger();
    const mockFetch = jest.fn().mockResolvedValue(
      createMockResponse({}, 200, { etag: '"abc"', 'client-request-id': 'req-1' }),
    );

    const client = new GraphClient(tokenProvider, logger, mockFetch);
    const response = await client.post('https://graph.microsoft.com/test', {});

    expect(response.headers.etag).toBe('"abc"');
    expect(response.headers['client-request-id']).toBe('req-1');
  });

  it('retries on 429 then succeeds', async () => {
    const tokenProvider = createMockTokenProvider();
    const logger = new TestLogger();
    const mockFetch = jest.fn()
      .mockResolvedValueOnce(createMockResponse({}, 429))
      .mockResolvedValueOnce(createMockResponse({ result: 'ok' }));

    const client = new GraphClient(tokenProvider, logger, mockFetch);
    const response = await client.post('https://graph.microsoft.com/test', {});

    expect(mockFetch).toHaveBeenCalledTimes(2);
    expect(response.body).toEqual({ result: 'ok' });
  }, 15000);

  it('retries on 500 then succeeds', async () => {
    const tokenProvider = createMockTokenProvider();
    const logger = new TestLogger();
    const mockFetch = jest.fn()
      .mockResolvedValueOnce(createMockResponse({}, 500))
      .mockResolvedValueOnce(createMockResponse({ data: 'ok' }));

    const client = new GraphClient(tokenProvider, logger, mockFetch);
    const response = await client.post('https://graph.microsoft.com/test', {});

    expect(mockFetch).toHaveBeenCalledTimes(2);
    expect(response.body).toEqual({ data: 'ok' });
  }, 15000);

  it('throws GraphApiError on 401', async () => {
    const tokenProvider = createMockTokenProvider();
    const logger = new TestLogger();
    const mockFetch = jest.fn()
      .mockResolvedValue(createMockResponse({ error: 'Unauthorized' }, 401))
      .mockResolvedValue(createMockResponse({ error: 'Unauthorized' }, 401))
      .mockResolvedValue(createMockResponse({ error: 'Unauthorized' }, 401))
      .mockResolvedValue(createMockResponse({ error: 'Unauthorized' }, 401));

    const client = new GraphClient(tokenProvider, logger, mockFetch);

    await expect(
      client.post('https://graph.microsoft.com/test', {}),
    ).rejects.toThrow(GraphApiError);
  });

  it('throws GraphApiError on 403', async () => {
    const tokenProvider = createMockTokenProvider();
    const logger = new TestLogger();
    const mockFetch = jest.fn().mockResolvedValue(
      createMockResponse({ error: 'Forbidden' }, 403),
    );

    const client = new GraphClient(tokenProvider, logger, mockFetch);

    await expect(
      client.post('https://graph.microsoft.com/test', {}),
    ).rejects.toThrow('Forbidden');
  });

  it('throws GraphApiError on 402', async () => {
    const tokenProvider = createMockTokenProvider();
    const logger = new TestLogger();
    const mockFetch = jest.fn().mockResolvedValue(
      createMockResponse({ error: 'PaymentRequired' }, 402),
    );

    const client = new GraphClient(tokenProvider, logger, mockFetch);

    await expect(
      client.post('https://graph.microsoft.com/test', {}),
    ).rejects.toThrow('Payment Required');
  });

  it('handles 202 Accepted', async () => {
    const tokenProvider = createMockTokenProvider();
    const logger = new TestLogger();
    const mockFetch = jest.fn().mockResolvedValue({
      ok: false,
      status: 202,
      statusText: 'Accepted',
      headers: {
        forEach: (cb: (value: string, key: string) => void) => {
          cb('/poll/123', 'location');
        },
      },
    });

    const client = new GraphClient(tokenProvider, logger, mockFetch);
    const response = await client.post('https://graph.microsoft.com/test', {});

    expect(response.statusCode).toBe(202);
    expect(response.headers.location).toBe('/poll/123');
  });

  it('handles 204 No Content', async () => {
    const tokenProvider = createMockTokenProvider();
    const logger = new TestLogger();
    const mockFetch = jest.fn().mockResolvedValue({
      ok: true,
      status: 204,
      statusText: 'No Content',
      headers: {
        forEach: jest.fn(),
      },
    });

    const client = new GraphClient(tokenProvider, logger, mockFetch);
    const response = await client.post('https://graph.microsoft.com/test', {});

    expect(response.statusCode).toBe(204);
  });

  it('does not include Authorization header value in debug logs', async () => {
    const tokenProvider = createMockTokenProvider();
    const logger = new TestLogger();
    const mockFetch = jest.fn().mockResolvedValue(
      createMockResponse({ result: 'ok' }),
    );

    const client = new GraphClient(tokenProvider, logger, mockFetch);
    await client.post('https://graph.microsoft.com/test', {});

    const logMessages = logger.calls.map((c) => c.message).join(' ');
    expect(logMessages).not.toContain('mock-token');
  });

  it('throws GraphApiError on 404', async () => {
    const tokenProvider = createMockTokenProvider();
    const logger = new TestLogger();
    const mockFetch = jest.fn().mockResolvedValue(
      createMockResponse({ error: 'NotFound' }, 404),
    );

    const client = new GraphClient(tokenProvider, logger, mockFetch);

    await expect(
      client.post('https://graph.microsoft.com/test', {}),
    ).rejects.toThrow('Not Found');
  });

  it('throws generic GraphApiError for unhandled error status', async () => {
    const tokenProvider = createMockTokenProvider();
    const logger = new TestLogger();
    const mockFetch = jest.fn().mockResolvedValue(
      createMockResponse({ error: 'Conflict' }, 409),
    );

    const client = new GraphClient(tokenProvider, logger, mockFetch);

    await expect(
      client.post('https://graph.microsoft.com/test', {}),
    ).rejects.toThrow('Graph API error: 409');
  });

  it('retries on network error then succeeds', async () => {
    const tokenProvider = createMockTokenProvider();
    const logger = new TestLogger();
    const mockFetch = jest.fn()
      .mockRejectedValueOnce(new Error('ECONNRESET'))
      .mockResolvedValueOnce(createMockResponse({ result: 'ok' }));

    const client = new GraphClient(tokenProvider, logger, mockFetch);
    const response = await client.post('https://graph.microsoft.com/test', {});

    expect(mockFetch).toHaveBeenCalledTimes(2);
    expect(response.body).toEqual({ result: 'ok' });
  }, 15000);

  it('throws after exhausting all retries on network error', async () => {
    const tokenProvider = createMockTokenProvider();
    const logger = new TestLogger();
    const mockFetch = jest.fn().mockRejectedValue(new Error('ECONNREFUSED'));

    const client = new GraphClient(tokenProvider, logger, mockFetch);

    await expect(
      client.post('https://graph.microsoft.com/test', {}),
    ).rejects.toThrow('Network error');
    expect(mockFetch).toHaveBeenCalledTimes(4); // 1 initial + 3 retries
  }, 30000);

  it('handles non-Error throw from network', async () => {
    const tokenProvider = createMockTokenProvider();
    const logger = new TestLogger();
    const mockFetch = jest.fn().mockRejectedValue('string error');

    const client = new GraphClient(tokenProvider, logger, mockFetch);

    await expect(
      client.post('https://graph.microsoft.com/test', {}),
    ).rejects.toThrow('Network error');
  }, 30000);

  it('throws when JSON parse fails', async () => {
    const tokenProvider = createMockTokenProvider();
    const logger = new TestLogger();
    const mockFetch = jest.fn().mockResolvedValue({
      ok: true,
      status: 200,
      statusText: 'OK',
      json: jest.fn().mockRejectedValue(new Error('Invalid JSON')),
      headers: { forEach: jest.fn() },
    });

    const client = new GraphClient(tokenProvider, logger, mockFetch);

    await expect(
      client.post('https://graph.microsoft.com/test', {}),
    ).rejects.toThrow('Failed to parse JSON');
  });

  it('handles error.text() failure gracefully', async () => {
    const tokenProvider = createMockTokenProvider();
    const logger = new TestLogger();
    const mockFetch = jest.fn().mockResolvedValue({
      ok: false,
      status: 400,
      statusText: 'Bad Request',
      text: jest.fn().mockRejectedValue(new Error('Read error')),
      headers: { forEach: jest.fn() },
    });

    const client = new GraphClient(tokenProvider, logger, mockFetch);

    await expect(
      client.post('https://graph.microsoft.com/test', {}),
    ).rejects.toThrow('Graph API error: 400');
  });

  it('exhausts retries on 500 and throws', async () => {
    const tokenProvider = createMockTokenProvider();
    const logger = new TestLogger();
    const mockFetch = jest.fn().mockResolvedValue(
      createMockResponse({ error: 'Internal' }, 500),
    );

    const client = new GraphClient(tokenProvider, logger, mockFetch);

    await expect(
      client.post('https://graph.microsoft.com/test', {}),
    ).rejects.toThrow('Graph API error: 500');
    expect(mockFetch).toHaveBeenCalledTimes(4); // 1 initial + 3 retries
  }, 30000);
});
