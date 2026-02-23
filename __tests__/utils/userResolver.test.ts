import { resolveUser } from '../../src/utils/userResolver';

describe('resolveUser', () => {
  it('returns explicit user-id when provided', () => {
    const result = resolveUser({
      userId: '12345678-1234-1234-1234-123456789abc',
      githubActor: 'octocat',
      userMap: '',
    });
    expect(result).toEqual({
      userId: '12345678-1234-1234-1234-123456789abc',
      source: 'explicit',
    });
  });

  it('returns user from map when no explicit user-id', () => {
    const result = resolveUser({
      userId: '',
      githubActor: 'octocat',
      userMap: '{"octocat": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"}',
    });
    expect(result).toEqual({
      userId: 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee',
      source: 'map',
    });
  });

  it('returns guest when actor not in map', () => {
    const result = resolveUser({
      userId: '',
      githubActor: 'unknown-user',
      userMap: '{"octocat": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"}',
    });
    expect(result).toEqual({
      userId: null,
      source: 'guest',
    });
  });

  it('returns guest when no user-id and no map', () => {
    const result = resolveUser({
      userId: '',
      githubActor: 'octocat',
      userMap: '',
    });
    expect(result).toEqual({
      userId: null,
      source: 'guest',
    });
  });

  it('prioritizes explicit user-id over map', () => {
    const result = resolveUser({
      userId: '11111111-1111-1111-1111-111111111111',
      githubActor: 'octocat',
      userMap: '{"octocat": "22222222-2222-2222-2222-222222222222"}',
    });
    expect(result).toEqual({
      userId: '11111111-1111-1111-1111-111111111111',
      source: 'explicit',
    });
  });

  it('throws on invalid explicit user-id GUID', () => {
    expect(() =>
      resolveUser({
        userId: 'not-a-guid',
        githubActor: 'octocat',
        userMap: '',
      }),
    ).toThrow('Invalid GUID format');
  });

  it('throws on invalid GUID in map', () => {
    expect(() =>
      resolveUser({
        userId: '',
        githubActor: 'octocat',
        userMap: '{"octocat": "not-a-guid"}',
      }),
    ).toThrow('Invalid GUID format');
  });

  it('throws on malformed JSON map', () => {
    expect(() =>
      resolveUser({
        userId: '',
        githubActor: 'octocat',
        userMap: 'not json',
      }),
    ).toThrow('Invalid JSON');
  });
});
