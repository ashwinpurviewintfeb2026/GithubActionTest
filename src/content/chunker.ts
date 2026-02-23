/**
 * Content chunking logic. Pure functions, no side effects.
 */
import { v4 as uuidv4 } from 'uuid';
import { ContentChunk } from '../models/common';

/**
 * Splits content into chunks respecting a configurable size limit.
 * Handles UTF-8 character boundaries.
 */
export function chunkContent(
  content: string,
  chunkSizeKB: number,
  correlationId: string,
  name: string,
): ContentChunk[] {
  if (!content) {
    return [];
  }

  const chunkSizeBytes = chunkSizeKB * 1024;
  const encoder = new TextEncoder();
  const encoded = encoder.encode(content);

  if (encoded.length <= chunkSizeBytes) {
    return [
      {
        data: content,
        sequenceNumber: 0,
        isTruncated: false,
        identifier: uuidv4(),
        correlationId,
        name,
      },
    ];
  }

  const chunks: ContentChunk[] = [];
  let offset = 0;

  while (offset < encoded.length) {
    let end = Math.min(offset + chunkSizeBytes, encoded.length);

    // Don't split in the middle of a UTF-8 multi-byte character.
    // UTF-8 continuation bytes start with 10xxxxxx (0x80-0xBF).
    if (end < encoded.length) {
      while (end > offset && (encoded[end] & 0xc0) === 0x80) {
        end--;
      }
    }

    const chunkBytes = encoded.slice(offset, end);
    const decoder = new TextDecoder();
    const chunkText = decoder.decode(chunkBytes);

    const isLast = end >= encoded.length;

    chunks.push({
      data: chunkText,
      sequenceNumber: chunks.length,
      isTruncated: !isLast,
      identifier: uuidv4(),
      correlationId,
      name: `${name} [chunk ${chunks.length + 1}]`,
    });

    offset = end;
  }

  return chunks;
}
