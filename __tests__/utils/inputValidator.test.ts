import {
  validateGuid,
  validateEnum,
  validateRange,
  validateJsonMap,
  validateFilePatterns,
  parseAndValidateInt,
} from '../../src/utils/inputValidator';

describe('validateGuid', () => {
  it('accepts a valid GUID (lowercase)', () => {
    expect(validateGuid('12345678-1234-1234-1234-123456789abc', 'test')).toBe(
      '12345678-1234-1234-1234-123456789abc',
    );
  });

  it('accepts a valid GUID (uppercase)', () => {
    expect(validateGuid('12345678-1234-1234-1234-123456789ABC', 'test')).toBe(
      '12345678-1234-1234-1234-123456789ABC',
    );
  });

  it('trims whitespace', () => {
    expect(validateGuid('  12345678-1234-1234-1234-123456789abc  ', 'test')).toBe(
      '12345678-1234-1234-1234-123456789abc',
    );
  });

  it('rejects empty string', () => {
    expect(() => validateGuid('', 'test')).toThrow('Invalid GUID format');
  });

  it('rejects malformed GUID', () => {
    expect(() => validateGuid('not-a-guid', 'test')).toThrow('Invalid GUID format');
  });

  it('rejects GUID with SQL injection payload', () => {
    expect(() => validateGuid("12345678-1234-1234-1234-12345'; DROP TABLE--", 'test')).toThrow(
      'Invalid GUID format',
    );
  });

  it('rejects GUID with XSS payload', () => {
    expect(() => validateGuid('<script>alert(1)</script>', 'test')).toThrow(
      'Invalid GUID format',
    );
  });

  it('rejects GUID with shell metacharacters', () => {
    expect(() => validateGuid('$(whoami)', 'test')).toThrow('Invalid GUID format');
  });
});

describe('validateEnum', () => {
  const allowed = ['a', 'b', 'c'];

  it('accepts valid value', () => {
    expect(validateEnum('a', allowed, 'test')).toBe('a');
  });

  it('trims whitespace', () => {
    expect(validateEnum('  b  ', allowed, 'test')).toBe('b');
  });

  it('rejects invalid value', () => {
    expect(() => validateEnum('d', allowed, 'test')).toThrow('Invalid value for test');
  });
});

describe('validateRange', () => {
  it('accepts value in range', () => {
    expect(validateRange(5, 1, 10, 'test')).toBe(5);
  });

  it('accepts min boundary', () => {
    expect(validateRange(1, 1, 10, 'test')).toBe(1);
  });

  it('accepts max boundary', () => {
    expect(validateRange(10, 1, 10, 'test')).toBe(10);
  });

  it('rejects below min', () => {
    expect(() => validateRange(0, 1, 10, 'test')).toThrow('Invalid value for test');
  });

  it('rejects above max', () => {
    expect(() => validateRange(11, 1, 10, 'test')).toThrow('Invalid value for test');
  });

  it('rejects non-integer', () => {
    expect(() => validateRange(1.5, 1, 10, 'test')).toThrow('Invalid value for test');
  });
});

describe('validateJsonMap', () => {
  it('returns empty object for empty string', () => {
    expect(validateJsonMap('', 'test')).toEqual({});
  });

  it('returns empty object for whitespace', () => {
    expect(validateJsonMap('   ', 'test')).toEqual({});
  });

  it('parses valid JSON map', () => {
    expect(validateJsonMap('{"a": "b", "c": "d"}', 'test')).toEqual({
      a: 'b',
      c: 'd',
    });
  });

  it('rejects invalid JSON', () => {
    expect(() => validateJsonMap('not json', 'test')).toThrow('Invalid JSON');
  });

  it('rejects array', () => {
    expect(() => validateJsonMap('["a"]', 'test')).toThrow('must be a JSON object');
  });

  it('rejects non-string values', () => {
    expect(() => validateJsonMap('{"a": 123}', 'test')).toThrow('values must be strings');
  });
});

describe('validateFilePatterns', () => {
  it('accepts valid pattern', () => {
    expect(validateFilePatterns('**/*.ts', 'test')).toBe('**/*.ts');
  });

  it('rejects path traversal', () => {
    expect(() => validateFilePatterns('../../../etc/passwd', 'test')).toThrow(
      'path traversal',
    );
  });

  it('rejects embedded path traversal', () => {
    expect(() => validateFilePatterns('src/../../../etc/passwd', 'test')).toThrow(
      'path traversal',
    );
  });
});

describe('parseAndValidateInt', () => {
  it('parses valid integer', () => {
    expect(parseAndValidateInt('4', 1, 100, 'test')).toBe(4);
  });

  it('rejects non-numeric', () => {
    expect(() => parseAndValidateInt('abc', 1, 100, 'test')).toThrow('Invalid integer');
  });

  it('rejects out of range', () => {
    expect(() => parseAndValidateInt('200', 1, 100, 'test')).toThrow('Invalid value');
  });
});
