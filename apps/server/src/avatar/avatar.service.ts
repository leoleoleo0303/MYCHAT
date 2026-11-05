import {
  BadRequestException,
  Injectable,
  Logger,
  NotFoundException,
  ServiceUnavailableException,
} from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { InjectRepository } from '@nestjs/typeorm';
import { createHash, randomBytes } from 'node:crypto';
import { createReadStream } from 'node:fs';
import { lstat, mkdir, open, unlink } from 'node:fs/promises';
import { dirname, resolve, sep } from 'node:path';
import sharp from 'sharp';
import { DataSource, Repository } from 'typeorm';
import { User, UserAvatar } from '../database/entities';

const AVATAR_CONTENT_TYPE = 'image/webp';
const MAX_INPUT_PIXELS = 16_000_000;

export interface AvatarDownload {
  record: UserAvatar;
  absolutePath: string;
  etag: string;
}

@Injectable()
export class AvatarService {
  private readonly logger = new Logger(AvatarService.name);

  constructor(
    private readonly config: ConfigService,
    private readonly dataSource: DataSource,
    @InjectRepository(UserAvatar)
    private readonly avatars: Repository<UserAvatar>,
  ) {}

  async upload(
    userId: string,
    file: Express.Multer.File | undefined,
  ): Promise<{ avatarVersion: number }> {
    if (!file?.buffer || file.size <= 0) {
      throw new BadRequestException('multipart field avatar is required and cannot be empty');
    }
    if (file.size > this.config.getOrThrow<number>('MAX_AVATAR_BYTES')) {
      throw new BadRequestException('Avatar exceeds the configured size limit');
    }

    const output = await this.normalize(file.buffer);
    const storageKey = randomBytes(32).toString('hex');
    const absolutePath = this.storagePath(storageKey);
    await this.writeExclusive(absolutePath, output);

    let previousStorageKey: string | null = null;
    let version = 1;
    try {
      await this.dataSource.transaction(async (manager) => {
        const user = await manager
          .getRepository(User)
          .createQueryBuilder('user')
          .where('user.id = :userId', { userId })
          .setLock('pessimistic_write')
          .getOne();
        if (!user) {
          throw new NotFoundException('User not found');
        }

        const existing = await manager
          .getRepository(UserAvatar)
          .createQueryBuilder('avatar')
          .addSelect('avatar.storageKey')
          .where('avatar.userId = :userId', { userId })
          .setLock('pessimistic_write')
          .getOne();
        previousStorageKey = existing?.storageKey ?? null;
        version = (existing?.version ?? 0) + 1;

        const record = existing ?? manager.create(UserAvatar, { userId });
        record.storageKey = storageKey;
        record.contentType = AVATAR_CONTENT_TYPE;
        record.size = output.length;
        record.sha256 = createHash('sha256').update(output).digest('hex');
        record.version = version;
        await manager.save(UserAvatar, record);

        user.avatarVersion = version;
        await manager.save(User, user);
      });
    } catch (error) {
      await unlink(absolutePath).catch(() => undefined);
      throw error;
    }

    if (previousStorageKey && previousStorageKey !== storageKey) {
      await this.removeStoredFile(previousStorageKey);
    }
    return { avatarVersion: version };
  }

  async download(userId: string): Promise<AvatarDownload> {
    const record = await this.avatars
      .createQueryBuilder('avatar')
      .addSelect('avatar.storageKey')
      .innerJoin('avatar.user', 'user')
      .where('user.id = :userId', { userId })
      .getOne();
    if (!record) {
      throw new NotFoundException('User or avatar not found');
    }

    const absolutePath = this.storagePath(record.storageKey);
    try {
      const details = await lstat(absolutePath);
      if (!details.isFile() || details.size !== record.size) {
        throw new ServiceUnavailableException('Avatar storage is inconsistent');
      }
    } catch (error) {
      if (error instanceof ServiceUnavailableException) {
        throw error;
      }
      throw new NotFoundException('Avatar content is unavailable');
    }

    return {
      record,
      absolutePath,
      etag: `"${record.sha256}"`,
    };
  }

  async remove(userId: string): Promise<void> {
    const storageKey = await this.dataSource.transaction(async (manager) => {
      const user = await manager
        .getRepository(User)
        .createQueryBuilder('user')
        .where('user.id = :userId', { userId })
        .setLock('pessimistic_write')
        .getOne();
      if (!user) {
        throw new NotFoundException('User not found');
      }

      const record = await manager
        .getRepository(UserAvatar)
        .createQueryBuilder('avatar')
        .addSelect('avatar.storageKey')
        .where('avatar.userId = :userId', { userId })
        .setLock('pessimistic_write')
        .getOne();
      if (record) {
        await manager.remove(UserAvatar, record);
      }
      if (user.avatarVersion !== null) {
        user.avatarVersion = null;
        await manager.save(User, user);
      }
      return record?.storageKey ?? null;
    });

    if (storageKey) {
      await this.removeStoredFile(storageKey);
    }
  }

  open(absolutePath: string): ReturnType<typeof createReadStream> {
    return createReadStream(absolutePath);
  }

  private async normalize(input: Buffer): Promise<Buffer> {
    try {
      const image = sharp(input, {
        animated: false,
        failOn: 'error',
        limitInputPixels: MAX_INPUT_PIXELS,
      });
      const metadata = await image.metadata();
      if ((metadata.pages ?? 1) > 1) {
        throw new BadRequestException('Animated avatars are not supported');
      }
      return await image
        .rotate()
        .resize(512, 512, { fit: 'cover', position: 'centre' })
        .webp({ quality: 82 })
        .toBuffer();
    } catch (error) {
      if (error instanceof BadRequestException) {
        throw error;
      }
      throw new BadRequestException('Avatar must be a supported image within 16 MP');
    }
  }

  private async writeExclusive(absolutePath: string, data: Buffer): Promise<void> {
    await mkdir(dirname(absolutePath), { recursive: true });
    let handle: Awaited<ReturnType<typeof open>> | undefined;
    try {
      handle = await open(absolutePath, 'wx', 0o600);
      await handle.writeFile(data);
      await handle.sync();
      await handle.close();
      handle = undefined;
    } catch (error) {
      if (handle) {
        await handle.close().catch(() => undefined);
      }
      await unlink(absolutePath).catch(() => undefined);
      throw error;
    }
  }

  private async removeStoredFile(
    storageKey: string,
    required = false,
  ): Promise<void> {
    const absolutePath = this.storagePath(storageKey);
    let lastError: unknown;
    for (let attempt = 0; attempt < 3; attempt += 1) {
      try {
        await unlink(absolutePath);
        return;
      } catch (error) {
        if (
          typeof error === 'object' &&
          error !== null &&
          'code' in error &&
          (error as { code?: unknown }).code === 'ENOENT'
        ) {
          return;
        }
        lastError = error;
      }
    }
    if (required) {
      throw new ServiceUnavailableException('Could not remove avatar content', {
        cause: lastError,
      });
    }
    this.logger.warn('Could not remove a superseded avatar file');
  }

  private storagePath(storageKey: string): string {
    if (!/^[a-f0-9]{64}$/.test(storageKey)) {
      throw new ServiceUnavailableException('Avatar storage key is invalid');
    }
    const root = resolve(this.config.getOrThrow<string>('AVATAR_STORAGE_PATH'));
    const candidate = resolve(root, storageKey.slice(0, 2), `${storageKey}.webp`);
    if (!candidate.startsWith(`${root}${sep}`)) {
      throw new ServiceUnavailableException('Avatar storage path is invalid');
    }
    return candidate;
  }
}
