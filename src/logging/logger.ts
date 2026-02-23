/**
 * Logger interface that abstracts @actions/core logging methods.
 * All business logic modules depend on this interface, not @actions/core directly.
 */
export interface Logger {
  debug(message: string): void;
  info(message: string): void;
  warning(message: string): void;
  error(message: string): void;
  notice(message: string): void;
  startGroup(name: string): void;
  endGroup(): void;
}

/**
 * CoreLogger delegates to @actions/core methods.
 * This is the only Logger implementation that imports @actions/core.
 */
export class CoreLogger implements Logger {
  private readonly core: {
    debug: (message: string) => void;
    info: (message: string) => void;
    warning: (message: string) => void;
    error: (message: string) => void;
    notice: (message: string) => void;
    startGroup: (name: string) => void;
    endGroup: () => void;
  };

  constructor(core: {
    debug: (message: string) => void;
    info: (message: string) => void;
    warning: (message: string) => void;
    error: (message: string) => void;
    notice: (message: string) => void;
    startGroup: (name: string) => void;
    endGroup: () => void;
  }) {
    this.core = core;
  }

  debug(message: string): void {
    this.core.debug(message);
  }

  info(message: string): void {
    this.core.info(message);
  }

  warning(message: string): void {
    this.core.warning(message);
  }

  error(message: string): void {
    this.core.error(message);
  }

  notice(message: string): void {
    this.core.notice(message);
  }

  startGroup(name: string): void {
    this.core.startGroup(name);
  }

  endGroup(): void {
    this.core.endGroup();
  }
}

/**
 * NullLogger discards all log output. Useful for tests that don't care about logs.
 */
export class NullLogger implements Logger {
  debug(_message: string): void { /* no-op */ }
  info(_message: string): void { /* no-op */ }
  warning(_message: string): void { /* no-op */ }
  error(_message: string): void { /* no-op */ }
  notice(_message: string): void { /* no-op */ }
  startGroup(_name: string): void { /* no-op */ }
  endGroup(): void { /* no-op */ }
}

/**
 * TestLogger captures all log calls for assertion in tests.
 */
export class TestLogger implements Logger {
  readonly calls: { level: string; message: string }[] = [];
  readonly groups: string[] = [];

  debug(message: string): void {
    this.calls.push({ level: 'debug', message });
  }

  info(message: string): void {
    this.calls.push({ level: 'info', message });
  }

  warning(message: string): void {
    this.calls.push({ level: 'warning', message });
  }

  error(message: string): void {
    this.calls.push({ level: 'error', message });
  }

  notice(message: string): void {
    this.calls.push({ level: 'notice', message });
  }

  startGroup(name: string): void {
    this.groups.push(name);
    this.calls.push({ level: 'group', message: name });
  }

  endGroup(): void {
    this.calls.push({ level: 'endgroup', message: '' });
  }
}
