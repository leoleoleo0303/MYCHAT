import {
  BadRequestException,
  ForbiddenException,
  Injectable,
  NotFoundException,
  ServiceUnavailableException,
} from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { InjectRepository } from '@nestjs/typeorm';
import { createHash, randomBytes, randomUUID } from 'node:crypto';
import { createReadStream } from 'node:fs';
import { mkdir, lstat, open, unlink } from 'node:fs/promises';
import { dirname, resolve, sep } from 'node:path';
import { Repository } from 'typeorm';
import type { AccessPrincipal } from '../common/auth-context';
import { ConversationMember, EncryptedFile } from '../database/entities';

interface DownloadRecord {
  record: EncryptedFile;
  absolutePath: string;
}

@Injectable()
export class FilesService {
  constructor(
    private readonly config: ConfigService,
    @InjectRepository(EncryptedFile)
    private readonly encryptedFiles: Repository<EncryptedFile>,
    @InjectRepository(ConversationMember)
    private readonly members: Repository<ConversationMember>,
  ) {}

  async upload(
    principal: AccessPrincipal,
    conversationId: string,
    file: Express.Multer.File | undefined,
  ): Promise<object> {
    if (!file?.buffer || file.size <= 0) {
      throw new BadRequestException('ciphertext file is required and cannot be empty');
    }
    await this.assertMember(principal.userId, conversationId);

    const maximum = this.config.getOrThrow<number>('MAX_ENCRYPTED_FILE_BYTES');
    if (file.size > maximum) {
      throw new BadRequestException('Encrypted file exceeds the configured limit');
    }

    const storageKey = randomBytes(32).toString('hex');
    const absolutePath = this.storagePath(storageKey);
    await mkdir(dirname(absolutePath), { recursive: true });
    const sha256 = createHash('sha256').update(file.buffer).digest('hex');

    const record = this.encryptedFiles.create({
      id: randomUUID(),
      conversationId,
      uploaderUserId: principal.userId,
      uploaderDeviceId: principal.deviceId,
      storageKey,
      sha256,
      size: file.size,
    });
    let ownsPath = false;
    let handle: Awaited<ReturnType<typeof open>> | undefined;
    try {
      handle = await open(absolutePath, 'wx', 0o600);
      ownsPath = true;
      await handle.writeFile(file.buffer);
      await handle.sync();
      await handle.close();
      handle = undefined;
      await this.encryptedFiles.save(record);
    } catch (error) {
      if (handle) {
        await handle.close().catch(() => undefined);
      }
      if (ownsPath) {
        await unlink(absolutePath).catch(() => undefined);
      }
      throw error;
    }

    return {
      id: record.id,
      conversationId: record.conversationId,
      sha256: record.sha256,
      size: record.size,
      createdAt: record.createdAt,
    };
  }

  async download(userId: string, fileId: string): Promise<DownloadRecord> {
    const record = await this.encryptedFiles
      .createQueryBuilder('file')
      .addSelect('file.storageKey')
      .where('file.id = :fileId', { fileId })
      .getOne();
    if (!record) {
      throw new NotFoundException('Encrypted file not found');
    }
    await this.assertMember(userId, record.conversationId);

    const absolutePath = this.storagePath(record.storageKey);
    try {
      const details = await lstat(absolutePath);
      if (!details.isFile() || details.size !== record.size) {
        throw new ServiceUnavailableException('Encrypted file storage is inconsistent');
      }
    } catch (error) {
      if (error instanceof ServiceUnavailableException) {
        throw error;
      }
      throw new NotFoundException('Encrypted file content is unavailable');
    }
    return { record, absolutePath };
  }

  open(absolutePath: string): ReturnType<typeof createReadStream> {
    return createReadStream(absolutePath);
  }

  /**
   * Returns the on-disk paths of a conversation's ciphertexts. Call before the
   * conversation row is deleted (rows cascade, files on disk do not), then pass
   * the result to {@link removeStoredFiles} after the delete commits.
   */
  async storedPathsForConversation(conversationId: string): Promise<string[]> {
    const records = await this.encryptedFiles
      .createQueryBuilder('file')
      .addSelect('file.storageKey')
      .where('file.conversationId = :conversationId', { conversationId })
      .getMany();
    return records.map((record) => this.storagePath(record.storageKey));
  }

  async removeStoredFiles(paths: readonly string[]): Promise<void> {
    await Promise.all(paths.map((path) => unlink(path).catch(() => undefined)));
  }

  private async assertMember(userId: string, conversationId: string): Promise<void> {
    if (!(await this.members.exists({ where: { userId, conversationId } }))) {
      throw new ForbiddenException('Conversation membership is required');
    }
  }

  private storagePath(storageKey: string): string {
    if (!/^[a-f0-9]{64}$/.test(storageKey)) {
      throw new ServiceUnavailableException('Encrypted file storage key is invalid');
    }
    const root = resolve(
      this.config.getOrThrow<string>('FILE_STORAGE_PATH'),
    );
    const candidate = resolve(root, storageKey);
    if (!candidate.startsWith(`${root}${sep}`)) {
      throw new ServiceUnavailableException('Encrypted file path is invalid');
    }
    return candidate;
  }
}
