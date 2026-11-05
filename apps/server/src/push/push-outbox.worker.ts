import {
  Injectable,
  Logger,
  OnApplicationBootstrap,
  OnApplicationShutdown,
} from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { InjectRepository } from '@nestjs/typeorm';
import { DataSource, IsNull, Repository } from 'typeorm';
import {
  PushOutbox,
  PushOutboxStatus,
  PushProvider,
  PushRegistration,
} from '../database/entities';
import { FirebaseMessagingService } from './firebase-messaging.service';
import { PushTokenCryptoService } from './push-token-crypto.service';

const CLAIM_BATCH_SIZE = 20;
const FCM_BATCH_SIZE = 500;
const INVALID_TOKEN_CODES = new Set([
  'messaging/registration-token-not-registered',
  'messaging/invalid-registration-token',
]);
const DATA_KEYS = [
  'type',
  'version',
  'messageId',
  'conversationId',
  'senderUserId',
  'kind',
] as const;

interface ClaimedOutbox {
  id: string;
  recipientUserId: string;
  payload: Record<string, unknown>;
  attempts: number;
  lockedAt: Date;
}

interface RegistrationToken {
  registration: PushRegistration;
  token: string;
}

class PermanentPushError extends Error {
  constructor(readonly code: string) {
    super(code);
  }
}

@Injectable()
export class PushOutboxWorker
  implements OnApplicationBootstrap, OnApplicationShutdown
{
  private readonly logger = new Logger(PushOutboxWorker.name);
  private readonly pollMs: number;
  private readonly maxAttempts: number;
  private timer: NodeJS.Timeout | undefined;
  private running: Promise<void> | undefined;

  constructor(
    private readonly config: ConfigService,
    private readonly dataSource: DataSource,
    private readonly firebase: FirebaseMessagingService,
    private readonly tokenCrypto: PushTokenCryptoService,
    @InjectRepository(PushRegistration)
    private readonly registrations: Repository<PushRegistration>,
    @InjectRepository(PushOutbox)
    private readonly outbox: Repository<PushOutbox>,
  ) {
    this.pollMs = config.getOrThrow<number>('PUSH_OUTBOX_POLL_MS');
    this.maxAttempts = config.getOrThrow<number>(
      'PUSH_OUTBOX_MAX_ATTEMPTS',
    );
  }

  onApplicationBootstrap(): void {
    if (!this.firebase.enabled) {
      return;
    }
    this.poll();
    this.timer = setInterval(() => this.poll(), this.pollMs);
    this.timer.unref();
  }

  async onApplicationShutdown(): Promise<void> {
    if (this.timer) {
      clearInterval(this.timer);
      this.timer = undefined;
    }
    await this.running;
  }

  private poll(): void {
    if (this.running) {
      return;
    }
    const run = this.processBatch()
      .catch((error: unknown) => {
        this.logger.error(`Push outbox poll failed: ${this.errorCode(error)}`);
      })
      .finally(() => {
        if (this.running === run) {
          this.running = undefined;
        }
      });
    this.running = run;
  }

  private async processBatch(): Promise<void> {
    const jobs = await this.claim();
    await Promise.all(jobs.map((job) => this.processJob(job)));
  }

  private async processJob(job: ClaimedOutbox): Promise<void> {
    try {
      await this.deliver(job);
      await this.outbox.update(
        {
          id: job.id,
          status: PushOutboxStatus.PROCESSING,
          attempts: job.attempts,
          lockedAt: job.lockedAt,
        },
        {
          status: PushOutboxStatus.COMPLETED,
          lockedAt: null,
          lastErrorCode: null,
        },
      );
    } catch (error) {
      const code = this.errorCode(error);
      const permanent = error instanceof PermanentPushError;
      await this.reschedule(job, code, permanent);
      this.logger.warn(`Push outbox job ${job.id} failed with ${code}`);
    }
  }

  private async claim(): Promise<ClaimedOutbox[]> {
    const staleBefore = new Date(
      Date.now() - Math.max(5 * 60_000, this.pollMs * 12),
    );
    const claimedAt = new Date();
    return this.dataSource.transaction(async (manager) => {
      await manager.query(
        `UPDATE push_outbox
         SET status = $1, locked_at = NULL, last_error_code = $2, updated_at = NOW()
         WHERE attempts >= $5
           AND (
             (status = $3 AND locked_at <= $4)
             OR status = $6
           )`,
        [
          PushOutboxStatus.FAILED,
          'MAX_ATTEMPTS',
          PushOutboxStatus.PROCESSING,
          staleBefore,
          this.maxAttempts,
          PushOutboxStatus.PENDING,
        ],
      );

      const result: unknown = await manager.query(
        `WITH candidates AS (
           SELECT id
           FROM push_outbox
           WHERE attempts < $1
             AND (
               (status = $2 AND available_at <= NOW())
               OR (status = $3 AND locked_at <= $4)
             )
           ORDER BY available_at ASC, created_at ASC, id ASC
           FOR UPDATE SKIP LOCKED
           LIMIT $5
         )
         UPDATE push_outbox AS job
         SET status = $3,
             attempts = job.attempts + 1,
             locked_at = $6,
             last_error_code = NULL,
             updated_at = NOW()
         FROM candidates
         WHERE job.id = candidates.id
         RETURNING job.id,
                   job.recipient_user_id AS "recipientUserId",
                   job.payload,
                   job.attempts,
                   job.locked_at AS "lockedAt"`,
        [
          this.maxAttempts,
          PushOutboxStatus.PENDING,
          PushOutboxStatus.PROCESSING,
          staleBefore,
          CLAIM_BATCH_SIZE,
          claimedAt,
        ],
      );
      return Array.isArray(result) ? (result as ClaimedOutbox[]) : [];
    });
  }

  private async deliver(job: ClaimedOutbox): Promise<void> {
    const data = this.pushData(job.payload);
    const registrations = await this.registrations
      .createQueryBuilder('registration')
      .addSelect([
        'registration.tokenCiphertext',
        'registration.tokenIv',
        'registration.tokenTag',
      ])
      .innerJoin(
        'registration.device',
        'device',
        'device.revokedAt IS NULL AND device.userId = registration.userId',
      )
      .innerJoin(
        'registration.session',
        'session',
        `session.revokedAt IS NULL
         AND session.expiresAt > :now
         AND session.userId = registration.userId
         AND session.deviceId = registration.deviceId`,
        { now: new Date() },
      )
      .where('registration.userId = :recipientUserId', {
        recipientUserId: job.recipientUserId,
      })
      .andWhere('registration.provider = :provider', {
        provider: PushProvider.FCM,
      })
      .andWhere('registration.invalidatedAt IS NULL')
      .getMany();

    const tokens: RegistrationToken[] = [];
    for (const registration of registrations) {
      try {
        tokens.push({
          registration,
          token: this.tokenCrypto.decrypt(registration),
        });
      } catch {
        await this.registrations.update(
          { id: registration.id, invalidatedAt: IsNull() },
          { invalidatedAt: new Date() },
        );
        this.logger.warn(
          `Invalidated push registration ${registration.id} after decryption failure`,
        );
      }
    }

    let transientCode: string | null = null;
    for (let offset = 0; offset < tokens.length; offset += FCM_BATCH_SIZE) {
      const batch = tokens.slice(offset, offset + FCM_BATCH_SIZE);
      const response = await this.firebase.send(
        batch.map((item) => item.token),
        data,
      );
      for (let index = 0; index < response.responses.length; index += 1) {
        const sendResponse = response.responses[index];
        if (!sendResponse || sendResponse.success) {
          continue;
        }
        const code = this.errorCode(sendResponse.error);
        const item = batch[index];
        if (item && INVALID_TOKEN_CODES.has(code)) {
          await this.registrations.update(
            { id: item.registration.id, invalidatedAt: IsNull() },
            { invalidatedAt: new Date() },
          );
        } else {
          transientCode ??= code;
        }
      }
    }
    if (transientCode) {
      throw new Error(transientCode);
    }
  }

  private async reschedule(
    job: ClaimedOutbox,
    code: string,
    permanent: boolean,
  ): Promise<void> {
    if (permanent || job.attempts >= this.maxAttempts) {
      await this.outbox.update(
        {
          id: job.id,
          status: PushOutboxStatus.PROCESSING,
          attempts: job.attempts,
          lockedAt: job.lockedAt,
        },
        {
          status: PushOutboxStatus.FAILED,
          lockedAt: null,
          lastErrorCode: code,
        },
      );
      return;
    }
    const exponent = Math.min(Math.max(job.attempts - 1, 0), 10);
    const delay = Math.min(60 * 60_000, this.pollMs * 2 ** exponent);
    await this.outbox.update(
      {
        id: job.id,
        status: PushOutboxStatus.PROCESSING,
        attempts: job.attempts,
        lockedAt: job.lockedAt,
      },
      {
        status: PushOutboxStatus.PENDING,
        availableAt: new Date(Date.now() + delay),
        lockedAt: null,
        lastErrorCode: code,
      },
    );
  }

  private pushData(payload: Record<string, unknown>): Record<string, string> {
    const data: Record<string, string> = {};
    for (const key of DATA_KEYS) {
      const value = payload[key];
      if (typeof value !== 'string' || value.length === 0) {
        throw new PermanentPushError('INVALID_PAYLOAD');
      }
      data[key] = value;
    }
    return data;
  }

  private errorCode(error: unknown): string {
    const candidate =
      typeof error === 'object' && error !== null && 'code' in error
        ? (error as { code?: unknown }).code
        : error instanceof Error
          ? error.message
          : undefined;
    const value = typeof candidate === 'string' ? candidate : 'UNKNOWN';
    return value.replace(/[^A-Za-z0-9_./-]/g, '_').slice(0, 128) || 'UNKNOWN';
  }
}
