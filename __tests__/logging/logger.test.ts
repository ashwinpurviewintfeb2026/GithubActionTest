import { CoreLogger, NullLogger, TestLogger } from '../../src/logging/logger';

describe('CoreLogger', () => {
  it('delegates debug to core.debug', () => {
    const core = {
      debug: jest.fn(),
      info: jest.fn(),
      warning: jest.fn(),
      error: jest.fn(),
      notice: jest.fn(),
      startGroup: jest.fn(),
      endGroup: jest.fn(),
    };
    const logger = new CoreLogger(core);

    logger.debug('test message');
    expect(core.debug).toHaveBeenCalledWith('test message');
  });

  it('delegates info to core.info', () => {
    const core = {
      debug: jest.fn(),
      info: jest.fn(),
      warning: jest.fn(),
      error: jest.fn(),
      notice: jest.fn(),
      startGroup: jest.fn(),
      endGroup: jest.fn(),
    };
    const logger = new CoreLogger(core);

    logger.info('info msg');
    expect(core.info).toHaveBeenCalledWith('info msg');
  });

  it('delegates warning to core.warning', () => {
    const core = {
      debug: jest.fn(),
      info: jest.fn(),
      warning: jest.fn(),
      error: jest.fn(),
      notice: jest.fn(),
      startGroup: jest.fn(),
      endGroup: jest.fn(),
    };
    const logger = new CoreLogger(core);

    logger.warning('warn msg');
    expect(core.warning).toHaveBeenCalledWith('warn msg');
  });

  it('delegates error to core.error', () => {
    const core = {
      debug: jest.fn(),
      info: jest.fn(),
      warning: jest.fn(),
      error: jest.fn(),
      notice: jest.fn(),
      startGroup: jest.fn(),
      endGroup: jest.fn(),
    };
    const logger = new CoreLogger(core);

    logger.error('error msg');
    expect(core.error).toHaveBeenCalledWith('error msg');
  });

  it('delegates notice to core.notice', () => {
    const core = {
      debug: jest.fn(),
      info: jest.fn(),
      warning: jest.fn(),
      error: jest.fn(),
      notice: jest.fn(),
      startGroup: jest.fn(),
      endGroup: jest.fn(),
    };
    const logger = new CoreLogger(core);

    logger.notice('notice msg');
    expect(core.notice).toHaveBeenCalledWith('notice msg');
  });

  it('delegates startGroup/endGroup to core', () => {
    const core = {
      debug: jest.fn(),
      info: jest.fn(),
      warning: jest.fn(),
      error: jest.fn(),
      notice: jest.fn(),
      startGroup: jest.fn(),
      endGroup: jest.fn(),
    };
    const logger = new CoreLogger(core);

    logger.startGroup('group1');
    logger.endGroup();
    expect(core.startGroup).toHaveBeenCalledWith('group1');
    expect(core.endGroup).toHaveBeenCalled();
  });
});

describe('NullLogger', () => {
  it('does not throw on any method', () => {
    const logger = new NullLogger();
    expect(() => {
      logger.debug('test');
      logger.info('test');
      logger.warning('test');
      logger.error('test');
      logger.notice('test');
      logger.startGroup('group');
      logger.endGroup();
    }).not.toThrow();
  });
});

describe('TestLogger', () => {
  it('captures log calls', () => {
    const logger = new TestLogger();

    logger.debug('d');
    logger.info('i');
    logger.warning('w');
    logger.error('e');
    logger.notice('n');
    logger.startGroup('g');
    logger.endGroup();

    expect(logger.calls).toEqual([
      { level: 'debug', message: 'd' },
      { level: 'info', message: 'i' },
      { level: 'warning', message: 'w' },
      { level: 'error', message: 'e' },
      { level: 'notice', message: 'n' },
      { level: 'group', message: 'g' },
      { level: 'endgroup', message: '' },
    ]);

    expect(logger.groups).toEqual(['g']);
  });
});
