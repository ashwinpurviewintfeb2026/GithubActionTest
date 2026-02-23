/**
 * GitHub content collection. Extracts content from GitHub event context.
 * The Octokit dependency is injected for testability.
 */
import { IContentCollector, CollectedContent } from '../api/interfaces';
import { Logger } from '../logging/logger';

/**
 * Minimal Octokit interface for the methods we actually use.
 */
export interface OctokitClient {
  rest: {
    pulls: {
      listFiles: (params: {
        owner: string;
        repo: string;
        pull_number: number;
        per_page: number;
        page: number;
      }) => Promise<{
        data: { filename: string; patch?: string; status: string }[];
      }>;
    };
  };
}

export interface GitHubContext {
  repo: { owner: string; repo: string };
  payload: {
    pull_request?: { number: number };
    before?: string;
    after?: string;
  };
}

export interface ExecFn {
  (commandLine: string, args?: string[]): Promise<number>;
  getExecOutput: (
    commandLine: string,
    args?: string[],
  ) => Promise<{ stdout: string; stderr: string; exitCode: number }>;
}

export interface FsReader {
  readFileSync: (path: string, encoding: 'utf-8') => string;
}

export interface GlobFn {
  (pattern: string): Promise<string[]>;
}

export class GitHubContentCollector implements IContentCollector {
  constructor(
    private readonly octokit: OctokitClient | null,
    private readonly context: GitHubContext,
    private readonly logger: Logger,
    private readonly execFn?: ExecFn,
    private readonly fsReader?: FsReader,
    private readonly globFn?: GlobFn,
    private readonly workspacePath?: string,
  ) {}

  async collect(
    contentSource: string,
    filePatterns: string,
    customContent: string,
  ): Promise<CollectedContent[]> {
    switch (contentSource) {
      case 'pr-diff':
        return this.collectPrDiff();
      case 'push-diff':
        return this.collectPushDiff();
      case 'files':
        return this.collectFiles(filePatterns);
      case 'custom':
        return this.collectCustom(customContent);
      default:
        throw new Error(`Unknown content source: ${contentSource}`);
    }
  }

  private async collectPrDiff(): Promise<CollectedContent[]> {
    if (!this.octokit) {
      throw new Error('Octokit client is required for pr-diff content source');
    }

    const prNumber = this.context.payload.pull_request?.number;
    if (!prNumber) {
      throw new Error('No pull request found in GitHub context. Is this a pull_request event?');
    }

    const { owner, repo } = this.context.repo;
    const results: CollectedContent[] = [];
    let page = 1;
    const perPage = 100;

    this.logger.info(`Collecting PR diff for PR #${prNumber}`);

    while (true) {
      const response = await this.octokit.rest.pulls.listFiles({
        owner,
        repo,
        pull_number: prNumber,
        per_page: perPage,
        page,
      });

      for (const file of response.data) {
        if (file.patch && file.status !== 'removed') {
          // Extract only added lines from the diff
          const addedLines = file.patch
            .split('\n')
            .filter((line) => line.startsWith('+') && !line.startsWith('+++'))
            .map((line) => line.substring(1))
            .join('\n');

          if (addedLines.trim()) {
            results.push({
              source: 'pr-diff',
              name: file.filename,
              data: addedLines,
            });
          }
        }
      }

      if (response.data.length < perPage) {
        break;
      }
      page++;
    }

    this.logger.info(`Collected ${results.length} file(s) from PR diff`);
    return results;
  }

  private async collectPushDiff(): Promise<CollectedContent[]> {
    if (!this.execFn) {
      throw new Error('Exec function is required for push-diff content source');
    }

    const before = this.context.payload.before;
    const after = this.context.payload.after;

    if (!before || !after) {
      throw new Error('Push event context missing before/after commit SHAs');
    }

    this.logger.info(`Collecting push diff (${before.substring(0, 7)}..${after.substring(0, 7)})`);

    const result = await this.execFn.getExecOutput('git', [
      'diff',
      '--no-color',
      `${before}...${after}`,
    ]);

    if (result.exitCode !== 0) {
      throw new Error(`git diff failed: ${result.stderr}`);
    }

    if (!result.stdout.trim()) {
      this.logger.info('No diff output from push');
      return [];
    }

    // Extract added lines from the diff
    const addedLines = result.stdout
      .split('\n')
      .filter((line) => line.startsWith('+') && !line.startsWith('+++'))
      .map((line) => line.substring(1))
      .join('\n');

    if (!addedLines.trim()) {
      return [];
    }

    this.logger.info('Collected push diff');
    return [
      {
        source: 'push-diff',
        name: `push-${after.substring(0, 7)}`,
        data: addedLines,
      },
    ];
  }

  private async collectFiles(filePatterns: string): Promise<CollectedContent[]> {
    if (!this.fsReader || !this.globFn) {
      throw new Error('File system reader and glob function are required for files content source');
    }

    this.logger.info(`Collecting files matching: ${filePatterns}`);

    const patterns = filePatterns.split('\n').map((p) => p.trim()).filter(Boolean);
    const results: CollectedContent[] = [];

    for (const pattern of patterns) {
      const fullPattern = this.workspacePath ? `${this.workspacePath}/${pattern}` : pattern;
      const files = await this.globFn(fullPattern);

      for (const filePath of files) {
        try {
          const data = this.fsReader.readFileSync(filePath, 'utf-8');
          if (data.trim()) {
            results.push({
              source: 'files',
              name: filePath,
              data,
            });
          }
        } catch (err: unknown) {
          const message = err instanceof Error ? err.message : String(err);
          this.logger.warning(`Failed to read file ${filePath}: ${message}`);
        }
      }
    }

    this.logger.info(`Collected ${results.length} file(s)`);
    return results;
  }

  private async collectCustom(customContent: string): Promise<CollectedContent[]> {
    if (!customContent.trim()) {
      this.logger.warning('Custom content is empty');
      return [];
    }

    this.logger.info('Using custom content');
    return [
      {
        source: 'custom',
        name: 'custom-content',
        data: customContent,
      },
    ];
  }
}
