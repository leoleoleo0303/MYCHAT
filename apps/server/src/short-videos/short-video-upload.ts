import { BadRequestException, CallHandler, ExecutionContext, Injectable, Logger, NestInterceptor } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { randomUUID } from 'node:crypto';
import { mkdir, unlink } from 'node:fs/promises';
import { resolve } from 'node:path';
import type { Request } from 'express';
import { diskStorage } from 'multer';
import { catchError } from 'rxjs';
import { MAX_SHORT_VIDEO_BYTES } from './short-video-media';

const logger = new Logger('ShortVideoUpload');

export function shortVideoStoragePath(config: ConfigService, name = ''): string {
  return resolve(config.getOrThrow<string>('FILE_STORAGE_PATH'), 'short-videos', name);
}

export function shortVideoUploadOptions(config: ConfigService) {
  const directory = shortVideoStoragePath(config);
  return {
    storage: diskStorage({
      destination: (_request, _file, callback) => {
        void mkdir(directory, { recursive: true }).then(
          () => callback(null, directory),
          error => callback(error, directory),
        );
      },
      filename: (_request, _file, callback) => callback(null, randomUUID()),
    }),
    limits: { fileSize: MAX_SHORT_VIDEO_BYTES + 1, files: 1, fields: 3, fieldSize: 2048 },
  };
}

export async function discardShortVideoUpload(file: Express.Multer.File | undefined): Promise<void> {
  if (!file?.path) return;
  try {
    await unlink(file.path);
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code !== 'ENOENT') {
      logger.error('Could not remove a failed short video upload', error);
    }
  }
}

@Injectable()
export class ShortVideoUploadInterceptor implements NestInterceptor {
  intercept(context: ExecutionContext, next: CallHandler) {
    const request = context.switchToHttp().getRequest<Request>();
    if (!request.is('multipart/form-data')) {
      throw new BadRequestException('请选择视频文件');
    }
    request.setTimeout(120_000);
    return next.handle().pipe(catchError(async error => {
      await discardShortVideoUpload(request.file);
      throw error;
    }));
  }
}
