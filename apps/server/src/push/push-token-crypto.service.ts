import { Injectable, ServiceUnavailableException } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import {
  createCipheriv,
  createDecipheriv,
  randomBytes,
} from 'node:crypto';
import type { PushRegistration } from '../database/entities';

interface EncryptedToken {
  tokenCiphertext: Buffer;
  tokenIv: Buffer;
  tokenTag: Buffer;
}

interface TokenContext {
  userId: string;
  deviceId: string;
  sessionId: string;
  provider: string;
}

@Injectable()
export class PushTokenCryptoService {
  private readonly key: Buffer | null;

  constructor(config: ConfigService) {
    const encoded = config.get<string>('PUSH_TOKEN_ENCRYPTION_KEY_BASE64');
    this.key = encoded ? Buffer.from(encoded, 'base64') : null;
  }

  encrypt(token: string, context: TokenContext): EncryptedToken {
    const key = this.requireKey();
    const tokenIv = randomBytes(12);
    const cipher = createCipheriv('aes-256-gcm', key, tokenIv);
    cipher.setAAD(this.aad(context));
    const tokenCiphertext = Buffer.concat([
      cipher.update(token, 'utf8'),
      cipher.final(),
    ]);
    return {
      tokenCiphertext,
      tokenIv,
      tokenTag: cipher.getAuthTag(),
    };
  }

  decrypt(registration: PushRegistration): string {
    const decipher = createDecipheriv(
      'aes-256-gcm',
      this.requireKey(),
      registration.tokenIv,
    );
    decipher.setAAD(this.aad(registration));
    decipher.setAuthTag(registration.tokenTag);
    return Buffer.concat([
      decipher.update(registration.tokenCiphertext),
      decipher.final(),
    ]).toString('utf8');
  }

  private requireKey(): Buffer {
    if (!this.key || this.key.length !== 32) {
      throw new ServiceUnavailableException(
        'Push token encryption is not configured',
      );
    }
    return this.key;
  }

  private aad(context: TokenContext): Buffer {
    return Buffer.from(
      [context.userId, context.deviceId, context.sessionId, context.provider].join(
        ':',
      ),
      'utf8',
    );
  }
}
