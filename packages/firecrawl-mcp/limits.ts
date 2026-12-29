// Byte and resource budgets shared by the sandbox launcher (binary.ts) and
// the offline worker (extract.ts); each side enforces them independently.
const MEBIBYTE = 1024 * 1024;

export const inputLimit = (isMedia: boolean) => (isMedia ? 256 : 32) * MEBIBYTE;

// Maximum extracted payload or parser JSON output in bytes.
export const OUTPUT_LIMIT = 256 * 1024;

export const FILE_LIMIT = 48 * MEBIBYTE;

// Maximum decoded pixel dimensions before invoking OCR decoders.
export const MAX_IMAGE_DIMENSION = 16_384;
export const MAX_IMAGE_PIXELS = 40_000_000;
