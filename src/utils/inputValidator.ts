/**
 * Input validation functions. All are pure functions: input -> output or throw.
 */

const GUID_REGEX = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/**
 * Validates that a string is a valid GUID format.
 * @throws Error if the value is not a valid GUID
 */
export function validateGuid(value: string, fieldName: string): string {
  const trimmed = value.trim();
  if (!GUID_REGEX.test(trimmed)) {
    throw new Error(
      `Invalid GUID format for ${fieldName}: "${trimmed}". Expected format: xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx`,
    );
  }
  return trimmed;
}

/**
 * Validates that a string is one of the allowed enum values.
 * @throws Error if the value is not in the allowed list
 */
export function validateEnum(
  value: string,
  allowed: readonly string[],
  fieldName: string,
): string {
  const trimmed = value.trim();
  if (!allowed.includes(trimmed)) {
    throw new Error(
      `Invalid value for ${fieldName}: "${trimmed}". Allowed values: ${allowed.join(', ')}`,
    );
  }
  return trimmed;
}

/**
 * Validates that a number is within a given range (inclusive).
 * @throws Error if the value is out of range
 */
export function validateRange(
  value: number,
  min: number,
  max: number,
  fieldName: string,
): number {
  if (!Number.isInteger(value) || value < min || value > max) {
    throw new Error(
      `Invalid value for ${fieldName}: ${value}. Must be an integer between ${min} and ${max}.`,
    );
  }
  return value;
}

/**
 * Parses and validates a JSON string as a Record<string, string>.
 * @throws Error if the JSON is invalid or values are not strings
 */
export function validateJsonMap(
  value: string,
  fieldName: string,
): Record<string, string> {
  if (!value.trim()) {
    return {};
  }

  let parsed: unknown;
  try {
    parsed = JSON.parse(value);
  } catch {
    throw new Error(
      `Invalid JSON for ${fieldName}: ${value.substring(0, 100)}`,
    );
  }

  if (typeof parsed !== 'object' || parsed === null || Array.isArray(parsed)) {
    throw new Error(
      `${fieldName} must be a JSON object, not ${Array.isArray(parsed) ? 'array' : typeof parsed}`,
    );
  }

  const obj = parsed as Record<string, unknown>;
  for (const [key, val] of Object.entries(obj)) {
    if (typeof val !== 'string') {
      throw new Error(
        `${fieldName} values must be strings. Key "${key}" has type ${typeof val}`,
      );
    }
  }

  return obj as Record<string, string>;
}

/**
 * Validates file patterns and rejects path traversal attempts.
 * @throws Error if the pattern contains path traversal sequences
 */
export function validateFilePatterns(value: string, fieldName: string): string {
  const trimmed = value.trim();
  if (trimmed.includes('..')) {
    throw new Error(
      `${fieldName} contains path traversal sequence "..". This is not allowed.`,
    );
  }
  return trimmed;
}

/**
 * Parses a string to an integer and validates range.
 * @throws Error if parsing fails or value is out of range
 */
export function parseAndValidateInt(
  value: string,
  min: number,
  max: number,
  fieldName: string,
): number {
  const parsed = parseInt(value, 10);
  if (isNaN(parsed)) {
    throw new Error(
      `Invalid integer for ${fieldName}: "${value}"`,
    );
  }
  return validateRange(parsed, min, max, fieldName);
}
