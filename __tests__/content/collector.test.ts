import { GitHubContentCollector, OctokitClient, GitHubContext } from '../../src/content/collector';
import { TestLogger } from '../../src/logging/logger';

describe('GitHubContentCollector', () => {
  const defaultContext: GitHubContext = {
    repo: { owner: 'test-owner', repo: 'test-repo' },
    payload: {},
  };

  describe('custom content', () => {
    it('returns custom content', async () => {
      const logger = new TestLogger();
      const collector = new GitHubContentCollector(null, defaultContext, logger);

      const result = await collector.collect('custom', '', 'Hello world');

      expect(result).toHaveLength(1);
      expect(result[0].source).toBe('custom');
      expect(result[0].data).toBe('Hello world');
    });

    it('returns empty array for empty custom content', async () => {
      const logger = new TestLogger();
      const collector = new GitHubContentCollector(null, defaultContext, logger);

      const result = await collector.collect('custom', '', '');

      expect(result).toHaveLength(0);
    });
  });

  describe('pr-diff', () => {
    it('fetches multiple pages when first page is full', async () => {
      const perPage = 100;
      const firstPageFiles = Array.from({ length: perPage }, (_, i) => ({
        filename: `file${i}.ts`,
        status: 'modified',
        patch: `+added line in file${i}`,
      }));
      const secondPageFiles = [
        { filename: 'last-file.ts', status: 'modified', patch: '+final line' },
      ];

      const listFilesMock = jest.fn()
        .mockResolvedValueOnce({ data: firstPageFiles })
        .mockResolvedValueOnce({ data: secondPageFiles });

      const octokit: OctokitClient = {
        rest: { pulls: { listFiles: listFilesMock } },
      };
      const context: GitHubContext = {
        repo: { owner: 'test', repo: 'repo' },
        payload: { pull_request: { number: 7 } },
      };
      const logger = new TestLogger();
      const collector = new GitHubContentCollector(octokit, context, logger);

      const result = await collector.collect('pr-diff', '', '');

      expect(listFilesMock).toHaveBeenCalledTimes(2);
      expect(result).toHaveLength(perPage + 1);
      expect(result[perPage].name).toBe('last-file.ts');
    });

    it('collects added lines from PR files', async () => {
      const octokit: OctokitClient = {
        rest: {
          pulls: {
            listFiles: jest.fn().mockResolvedValue({
              data: [
                {
                  filename: 'src/main.ts',
                  status: 'modified',
                  patch: '@@ -1,3 +1,5 @@\n line1\n-old line\n+new line\n+another new line\n line3',
                },
              ],
            }),
          },
        },
      };

      const context: GitHubContext = {
        repo: { owner: 'test', repo: 'repo' },
        payload: { pull_request: { number: 42 } },
      };

      const logger = new TestLogger();
      const collector = new GitHubContentCollector(octokit, context, logger);

      const result = await collector.collect('pr-diff', '', '');

      expect(result).toHaveLength(1);
      expect(result[0].name).toBe('src/main.ts');
      expect(result[0].data).toContain('new line');
      expect(result[0].data).toContain('another new line');
      expect(result[0].data).not.toContain('old line');
    });

    it('throws without pull_request context', async () => {
      const octokit: OctokitClient = {
        rest: { pulls: { listFiles: jest.fn() } },
      };
      const logger = new TestLogger();
      const collector = new GitHubContentCollector(octokit, defaultContext, logger);

      await expect(collector.collect('pr-diff', '', '')).rejects.toThrow('No pull request');
    });

    it('throws without octokit', async () => {
      const logger = new TestLogger();
      const collector = new GitHubContentCollector(null, defaultContext, logger);

      await expect(collector.collect('pr-diff', '', '')).rejects.toThrow('Octokit');
    });

    it('skips removed files', async () => {
      const octokit: OctokitClient = {
        rest: {
          pulls: {
            listFiles: jest.fn().mockResolvedValue({
              data: [
                { filename: 'deleted.ts', status: 'removed', patch: '-removed content' },
              ],
            }),
          },
        },
      };

      const context: GitHubContext = {
        repo: { owner: 'test', repo: 'repo' },
        payload: { pull_request: { number: 1 } },
      };

      const logger = new TestLogger();
      const collector = new GitHubContentCollector(octokit, context, logger);

      const result = await collector.collect('pr-diff', '', '');
      expect(result).toHaveLength(0);
    });
  });

  describe('push-diff', () => {
    it('collects diff between before and after', async () => {
      const execFn = Object.assign(jest.fn(), {
        getExecOutput: jest.fn().mockResolvedValue({
          stdout: '@@ -1,3 +1,5 @@\n line1\n+new pushed line\n line3',
          stderr: '',
          exitCode: 0,
        }),
      });

      const context: GitHubContext = {
        repo: { owner: 'test', repo: 'repo' },
        payload: { before: 'abc1234', after: 'def5678' },
      };

      const logger = new TestLogger();
      const collector = new GitHubContentCollector(null, context, logger, execFn);

      const result = await collector.collect('push-diff', '', '');

      expect(result).toHaveLength(1);
      expect(result[0].data).toContain('new pushed line');
    });

    it('throws without exec function', async () => {
      const logger = new TestLogger();
      const collector = new GitHubContentCollector(null, defaultContext, logger);

      await expect(collector.collect('push-diff', '', '')).rejects.toThrow('Exec function');
    });

    it('throws when before/after SHAs are missing from push context', async () => {
      const execFn = Object.assign(jest.fn(), {
        getExecOutput: jest.fn(),
      });
      const context: GitHubContext = {
        repo: { owner: 'test', repo: 'repo' },
        payload: {}, // no before/after
      };
      const logger = new TestLogger();
      const collector = new GitHubContentCollector(null, context, logger, execFn);

      await expect(collector.collect('push-diff', '', '')).rejects.toThrow('missing before/after');
    });

    it('throws when git diff exits with non-zero code', async () => {
      const execFn = Object.assign(jest.fn(), {
        getExecOutput: jest.fn().mockResolvedValue({
          stdout: '',
          stderr: 'fatal: not a git repository',
          exitCode: 128,
        }),
      });
      const context: GitHubContext = {
        repo: { owner: 'test', repo: 'repo' },
        payload: { before: 'abc1234', after: 'def5678' },
      };
      const logger = new TestLogger();
      const collector = new GitHubContentCollector(null, context, logger, execFn);

      await expect(collector.collect('push-diff', '', '')).rejects.toThrow('git diff failed');
    });

    it('returns empty array when git diff stdout is empty', async () => {
      const execFn = Object.assign(jest.fn(), {
        getExecOutput: jest.fn().mockResolvedValue({
          stdout: '',
          stderr: '',
          exitCode: 0,
        }),
      });
      const context: GitHubContext = {
        repo: { owner: 'test', repo: 'repo' },
        payload: { before: 'abc1234', after: 'def5678' },
      };
      const logger = new TestLogger();
      const collector = new GitHubContentCollector(null, context, logger, execFn);

      const result = await collector.collect('push-diff', '', '');
      expect(result).toHaveLength(0);
    });

    it('returns empty array when diff has no added lines', async () => {
      // Diff with only removed lines, no added lines
      const execFn = Object.assign(jest.fn(), {
        getExecOutput: jest.fn().mockResolvedValue({
          stdout: '@@ -1,3 +1,2 @@\n line1\n-removed line\n line3',
          stderr: '',
          exitCode: 0,
        }),
      });
      const context: GitHubContext = {
        repo: { owner: 'test', repo: 'repo' },
        payload: { before: 'abc1234', after: 'def5678' },
      };
      const logger = new TestLogger();
      const collector = new GitHubContentCollector(null, context, logger, execFn);

      const result = await collector.collect('push-diff', '', '');
      expect(result).toHaveLength(0);
    });
  });

  describe('files', () => {
    it('reads files matching glob pattern', async () => {
      const fsReader = {
        readFileSync: jest.fn().mockReturnValue('file content here'),
      };
      const globFn = jest.fn().mockResolvedValue(['/workspace/src/main.ts']);

      const logger = new TestLogger();
      const collector = new GitHubContentCollector(
        null, defaultContext, logger, undefined, fsReader, globFn,
      );

      const result = await collector.collect('files', '**/*.ts', '');

      expect(result).toHaveLength(1);
      expect(result[0].data).toBe('file content here');
    });

    it('logs warning and skips file on read error', async () => {
      const fsReader = {
        readFileSync: jest.fn().mockImplementation((p: string) => {
          if (p.includes('bad-file')) throw new Error('Permission denied');
          return 'good content';
        }),
      };
      const globFn = jest.fn().mockResolvedValue(['/workspace/bad-file.ts', '/workspace/good.ts']);

      const logger = new TestLogger();
      const collector = new GitHubContentCollector(
        null, defaultContext, logger, undefined, fsReader, globFn,
      );

      const result = await collector.collect('files', '**/*.ts', '');

      expect(result).toHaveLength(1);
      expect(result[0].data).toBe('good content');
      expect(logger.calls.some((c) => c.level === 'warning' && c.message.includes('Permission denied'))).toBe(true);
    });

    it('throws without fs reader', async () => {
      const logger = new TestLogger();
      const collector = new GitHubContentCollector(null, defaultContext, logger);

      await expect(collector.collect('files', '**/*', '')).rejects.toThrow('File system');
    });
  });

  describe('unknown source', () => {
    it('throws on unknown content source', async () => {
      const logger = new TestLogger();
      const collector = new GitHubContentCollector(null, defaultContext, logger);

      await expect(collector.collect('unknown', '', '')).rejects.toThrow('Unknown content source');
    });
  });
});
