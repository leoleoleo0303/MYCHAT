import {
  ConflictException,
  Injectable,
  ServiceUnavailableException,
} from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { InjectRepository } from '@nestjs/typeorm';
import { createHash, randomUUID } from 'node:crypto';
import { DataSource, Repository } from 'typeorm';
import type { AccessPrincipal } from '../common/auth-context';
import {
  PushProvider,
  PushRegistration,
} from '../database/entities';
import { PushTokenCryptoService } from './push-token-crypto.service';

function isUniqueViolation(error: unknown): boolean {
  return (
    typeof error === 'object' &&
    error !== null &&
    'code' in error &&
    (error as { code?: unknown }).code === '23505'
  );
}

@Injectable()
export class PushService {
  constructor(
    private readonly config: ConfigService,
    private readonly dataSource: DataSource,
    private readonly tokenCrypto: PushTokenCryptoService,
    @InjectRepository(PushRegistration)
    private readonly registrations: Repository<PushRegistration>,
  ) {}

  async registerFcmToken(
    principal: AccessPrincipal,
    token: string,
  ): Promise<void> {
    if (!this.config.getOrThrow<boolean>('FCM_ENABLED')) {
      throw new ServiceUnavailableException('FCM registration is disabled');
    }

    const tokenHash = createHash('sha256').update(token, 'utf8').digest('hex');
    const encrypted = this.tokenCrypto.encrypt(token, {
      userId: principal.userId,
      deviceId: principal.deviceId,
      sessionId: principal.sessionId,
      provider: PushProvider.FCM,
    });

    for (let attempt = 0; attempt < 2; attempt += 1) {
      try {
        await this.dataSource.transaction(async (manager) => {
          const candidates = await manager
            .getRepository(PushRegistration)
            .createQueryBuilder('registration')
            .addSelect('registration.tokenHash')
            .where(
              '(registration.deviceId = :deviceId AND registration.provider = :provider)',
              {
                deviceId: principal.deviceId,
                provider: PushProvider.FCM,
              },
            )
            .orWhere('registration.tokenHash = :tokenHash', { tokenHash })
            .orderBy('registration.id', 'ASC')
            .setLock('pessimistic_write')
            .getMany();

          const byDevice = candidates.find(
            (candidate) =>
              candidate.deviceId === principal.deviceId &&
              candidate.provider === PushProvider.FCM,
          );
          const byToken = candidates.find(
            (candidate) => candidate.tokenHash === tokenHash,
          );
          if (byDevice && byToken && byDevice.id !== byToken.id) {
            await manager.remove(PushRegistration, byToken);
          }

          const registration =
            byDevice ??
            byToken ??
            manager.create(PushRegistration, {
              id: randomUUID(),
              provider: PushProvider.FCM,
            });
          registration.userId = principal.userId;
          registration.deviceId = principal.deviceId;
          registration.sessionId = principal.sessionId;
          registration.provider = PushProvider.FCM;
          registration.tokenHash = tokenHash;
          registration.tokenCiphertext = encrypted.tokenCiphertext;
          registration.tokenIv = encrypted.tokenIv;
          registration.tokenTag = encrypted.tokenTag;
          registration.invalidatedAt = null;
          await manager.save(PushRegistration, registration);
        });
        return;
      } catch (error) {
        if (attempt === 0 && isUniqueViolation(error)) {
          continue;
        }
        if (isUniqueViolation(error)) {
          throw new ConflictException('FCM token registration changed concurrently');
        }
        throw error;
      }
    }
  }

  async removeFcmToken(principal: AccessPrincipal): Promise<void> {
    await this.registrations.delete({
      deviceId: principal.deviceId,
      provider: PushProvider.FCM,
    });
  }
}
