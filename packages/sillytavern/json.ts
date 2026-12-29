import { writeFileAtomic } from "../ts-lib/fs.ts";
import { decodeJsonFile, RecordUnknown } from "../ts-lib/schema.ts";

export const readObjectFile = (
  file: string,
  label: string,
): Record<string, unknown> => decodeJsonFile(RecordUnknown, file, label);

export const writePrivateFile = (target: string, content: string): void =>
  writeFileAtomic(target, content, {
    dirMode: 0o700,
    fsync: false,
    mode: 0o600,
  });
