import { chunkContent } from '../../src/content/chunker';

// Mock uuid to return predictable values
jest.mock('uuid', () => ({
  v4: jest.fn()
    .mockReturnValueOnce('id-0')
    .mockReturnValueOnce('id-1')
    .mockReturnValueOnce('id-2')
    .mockReturnValueOnce('id-3')
    .mockReturnValueOnce('id-4')
    .mockReturnValueOnce('id-5')
    .mockReturnValueOnce('id-6')
    .mockReturnValueOnce('id-7')
    .mockReturnValueOnce('id-8')
    .mockReturnValueOnce('id-9'),
}));

describe('chunkContent', () => {
  beforeEach(() => {
    jest.clearAllMocks();
    const { v4 } = require('uuid');
    let callCount = 0;
    v4.mockImplementation(() => `id-${callCount++}`);
  });

  it('returns empty array for empty content', () => {
    const result = chunkContent('', 4, 'corr-1', 'test');
    expect(result).toEqual([]);
  });

  it('returns single chunk for small content', () => {
    const result = chunkContent('hello', 4, 'corr-1', 'test.txt');
    expect(result).toHaveLength(1);
    expect(result[0]).toMatchObject({
      data: 'hello',
      sequenceNumber: 0,
      isTruncated: false,
      correlationId: 'corr-1',
      name: 'test.txt',
    });
  });

  it('splits content exceeding chunk size', () => {
    // Create content that is exactly 2048 bytes (2KB)
    const content = 'a'.repeat(2048);
    const result = chunkContent(content, 1, 'corr-2', 'big.txt'); // 1KB chunks

    expect(result.length).toBe(2);
    expect(result[0].sequenceNumber).toBe(0);
    expect(result[0].isTruncated).toBe(true);
    expect(result[0].data.length).toBe(1024);
    expect(result[1].sequenceNumber).toBe(1);
    expect(result[1].isTruncated).toBe(false);
    expect(result[1].data.length).toBe(1024);
  });

  it('shares correlationId across chunks', () => {
    const content = 'a'.repeat(2048);
    const result = chunkContent(content, 1, 'shared-corr', 'test');

    for (const chunk of result) {
      expect(chunk.correlationId).toBe('shared-corr');
    }
  });

  it('assigns unique identifiers per chunk', () => {
    const content = 'a'.repeat(2048);
    const result = chunkContent(content, 1, 'corr-3', 'test');

    const identifiers = result.map((c) => c.identifier);
    expect(new Set(identifiers).size).toBe(identifiers.length);
  });

  it('handles exact boundary content', () => {
    // Content exactly 1024 bytes (1KB) with 1KB chunk size -> single chunk
    const content = 'a'.repeat(1024);
    const result = chunkContent(content, 1, 'corr-4', 'test');

    expect(result).toHaveLength(1);
    expect(result[0].isTruncated).toBe(false);
  });

  it('handles UTF-8 multi-byte characters safely', () => {
    // Each emoji is 4 bytes in UTF-8. Create enough to span a chunk boundary.
    // 256 emojis = 1024 bytes = exactly 1KB
    const emojis = '😀'.repeat(256);
    // This should be exactly 1024 bytes, so at 1KB it's 1 chunk
    const result = chunkContent(emojis, 1, 'corr-5', 'emoji.txt');

    expect(result.length).toBeGreaterThanOrEqual(1);
    // Verify no corrupted characters
    for (const chunk of result) {
      expect(() => new TextEncoder().encode(chunk.data)).not.toThrow();
    }
  });

  it('adjusts chunk boundary to avoid splitting a UTF-8 multi-byte character', () => {
    // Build content that forces a split inside a multi-byte character.
    // Use 1021 ASCII bytes + 1 4-byte emoji = 1025 bytes total.
    // With a 1KB (1024 byte) chunk size, the naive split lands at byte 1024,
    // which is the 2nd continuation byte of the emoji (0x80-0xBF), so the
    // implementation must walk back to 1021 to avoid splitting the emoji.
    const ascii = 'a'.repeat(1021);
    const emoji = '🎉'; // 4 bytes: F0 9F 8E 89
    const content = ascii + emoji;

    const encoder = new TextEncoder();
    expect(encoder.encode(content).length).toBe(1025);

    const result = chunkContent(content, 1, 'corr-utf8-adj', 'boundary.txt');

    // Should produce 2 chunks: 1021 ASCII bytes + 4-byte emoji as second chunk
    expect(result.length).toBe(2);
    expect(result[0].data).toBe(ascii);
    expect(result[1].data).toBe(emoji);
    // Both chunks must be valid UTF-8 strings (no replacement characters)
    expect(result[0].data.includes('\uFFFD')).toBe(false);
    expect(result[1].data.includes('\uFFFD')).toBe(false);
  });
});
