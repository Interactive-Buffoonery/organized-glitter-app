import { open } from 'node:fs/promises';
import { basename, extname } from 'node:path';

const formats = new Map(
  ['jpeg', 'png', 'gif', 'webp', 'heic', 'heif'].map(ext => [ext, 'image/' + ext])
);
formats.set('jpg', 'image/jpeg');
export const extensions = [...formats.keys()];
export const maxBytes = 50 * 1024 * 1024;

export async function readPhoto(path) {
  const type = formats.get(extname(path).slice(1).toLowerCase());
  if (!type) throw new Error('Unsupported photo format');
  const file = await open(path, 'r');
  try {
    const stat = await file.stat();
    if (!stat.isFile() || !stat.size || stat.size > maxBytes) throw new Error('Invalid photo size');
    const bytes = Buffer.alloc(stat.size);
    let offset = 0;
    while (offset < bytes.length) {
      const { bytesRead } = await file.read(bytes, offset, bytes.length - offset);
      if (!bytesRead) throw new Error('Incomplete photo');
      offset += bytesRead;
    }
    return { type, name: basename(path), bytes };
  } finally {
    await file.close();
  }
}
