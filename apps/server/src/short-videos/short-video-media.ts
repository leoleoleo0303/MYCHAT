import { BadRequestException } from '@nestjs/common';
import { open, type FileHandle } from 'node:fs/promises';

export const MAX_SHORT_VIDEO_BYTES = 1024 * 1024 * 1024;
const MAX_DURATION_MS = 180_000;
const MAX_BOX_HEADERS = 20_000;

interface Box {
  type: string;
  start: number;
  end: number;
}

function invalidMp4(): never {
  throw new BadRequestException('请选择有效的 MP4 或 MOV 视频');
}

async function read(file: FileHandle, offset: number, length: number): Promise<Buffer> {
  const buffer = Buffer.alloc(length);
  const { bytesRead } = await file.read(buffer, 0, length, offset);
  if (bytesRead !== length) invalidMp4();
  return buffer;
}

async function* boxes(
  file: FileHandle, start: number, end: number, scan: { remaining: number },
): AsyncGenerator<Box> {
  let offset = start;
  while (offset < end) {
    if (--scan.remaining < 0 || end - offset < 8) invalidMp4();
    const header = await read(file, offset, 8);
    const length = header.readUInt32BE(0);
    const headerSize = length === 1 ? 16 : 8;
    if (end - offset < headerSize) invalidMp4();
    const size = length === 1
      ? Number((await read(file, offset + 8, 8)).readBigUInt64BE())
      : length || end - offset;
    if (size < headerSize || size > end - offset) invalidMp4();
    yield { type: header.toString('latin1', 4), start: offset + headerSize, end: offset + size };
    offset += size;
  }
}

async function child(
  file: FileHandle, parent: Box, type: string, scan: { remaining: number },
): Promise<Box | undefined> {
  for await (const box of boxes(file, parent.start, parent.end, scan)) {
    if (box.type === type) return box;
  }
  return undefined;
}

export async function shortVideoDuration(path: string, size: number): Promise<number> {
  const file = await open(path, 'r');
  const scan = { remaining: MAX_BOX_HEADERS };
  try {
    // Seek over large payloads. Only box headers and duration/type fields are read.
    let movie: Box | undefined;
    let hasFileType = false;
    let hasMediaData = false;
    for await (const box of boxes(file, 0, size, scan)) {
      if (box.type === 'ftyp' && box.end - box.start >= 8) hasFileType = true;
      if (box.type === 'moov') movie = box;
      if (box.type === 'mdat' && box.end > box.start) hasMediaData = true;
    }
    if (!hasFileType || !movie || !hasMediaData) invalidMp4();

    const header = await child(file, movie, 'mvhd', scan);
    if (!header || header.end - header.start < 20) invalidMp4();
    const version = (await read(file, header.start, 1))[0];
    if (version !== 0 && version !== 1) invalidMp4();
    const timescaleOffset = version === 1 ? 20 : 12;
    const fieldsLength = version === 1 ? 12 : 8;
    if (header.end - header.start < timescaleOffset + fieldsLength) invalidMp4();
    const durationFields = await read(file, header.start + timescaleOffset, fieldsLength);
    const timescale = durationFields.readUInt32BE(0);
    const duration = version === 1
      ? Number(durationFields.readBigUInt64BE(4))
      : durationFields.readUInt32BE(4);
    const durationMs = Math.ceil(duration * 1000 / timescale);
    if (!Number.isFinite(durationMs) || durationMs <= 0) invalidMp4();
    if (durationMs > MAX_DURATION_MS) {
      throw new BadRequestException('短视频时长上限为 3 分钟');
    }

    for await (const track of boxes(file, movie.start, movie.end, scan)) {
      if (track.type !== 'trak') continue;
      const media = await child(file, track, 'mdia', scan);
      if (!media) continue;
      const handler = await child(file, media, 'hdlr', scan);
      if (!handler || handler.end - handler.start < 12) continue;
      const type = await read(file, handler.start + 8, 4);
      if (type.toString('latin1') === 'vide') return durationMs;
    }
    return invalidMp4();
  } finally {
    await file.close();
  }
}
