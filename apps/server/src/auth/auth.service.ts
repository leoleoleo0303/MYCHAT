import {
  ConflictException,
  ForbiddenException,
  Injectable,
  UnauthorizedException,
} from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { JwtService } from '@nestjs/jwt';
import { InjectRepository } from '@nestjs/typeorm';
import { createHash, randomUUID, timingSafeEqual } from 'node:crypto';
import { DataSource, Repository } from 'typeorm';
import type { AccessPrincipal } from '../common/auth-context';
import { parseDurationSeconds } from '../config/environment';
import { Device, Session, User } from '../database/entities';
import { RealtimePublisher } from '../realtime/realtime-publisher.module';
import type { LoginDto, RegisterDto } from './auth.dto';
import { hashPassword, verifyPassword } from './password';

interface TokenPayload {
  sub: string;
  userId: string;
  deviceId: string;
  sessionId: string;
  jti: string;
  exp: number;
  type: 'access' | 'refresh';
}

export interface AuthResult {
  accessToken: string;
  refreshToken: string;
  accessTokenExpiresIn: number;
  user: {
    id: string;
    username: string;
    displayName: string;
    avatarVersion: number | null;
  };
  device: {
    id: string;
    name: string;
    platform: string;
  };
}

const UUID_V4 =
  /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

function sha256(value: string): string {
  return createHash('sha256').update(value, 'utf8').digest('hex');
}

function safeHashMatch(leftHex: string, rightHex: string): boolean {
  if (!/^[a-f0-9]{64}$/.test(leftHex) || !/^[a-f0-9]{64}$/.test(rightHex)) {
    return false;
  }
  return timingSafeEqual(Buffer.from(leftHex, 'hex'), Buffer.from(rightHex, 'hex'));
}

function isUniqueViolation(error: unknown): boolean {
  return (
    typeof error === 'object' &&
    error !== null &&
    'code' in error &&
    (error as { code?: unknown }).code === '23505'
  );
}

@Injectable()
export class AuthService {
  constructor(
    private readonly dataSource: DataSource,
    private readonly jwtService: JwtService,
    private readonly config: ConfigService,
    private readonly publisher: RealtimePublisher,
    @InjectRepository(User)
    private readonly users: Repository<User>,
    @InjectRepository(Device)
    private readonly devices: Repository<Device>,
    @InjectRepository(Session)
    private readonly sessions: Repository<Session>,
  ) {}

  async register(dto: RegisterDto): Promise<AuthResult> {
    const passwordHash = await hashPassword(dto.password);
    const user = this.users.create({
      id: randomUUID(),
      username: dto.username,
      displayName: dto.displayName,
      avatarVersion: null,
      passwordHash,
    });
    const device = this.devices.create({
      id: randomUUID(),
      userId: user.id,
      name: dto.deviceName,
      platform: dto.platform,
      encryptionPublicKey: dto.encryptionPublicKey,
      signingPublicKey: dto.signingPublicKey,
      lastSeenAt: new Date(),
      revokedAt: null,
    });
    const session = this.newSession(user.id, device.id);
    const tokens = await this.issueTokens(user.id, device.id, session.id);
    session.refreshTokenHash = sha256(tokens.refreshToken);

    try {
      await this.dataSource.transaction(async (manager) => {
        await manager.save(User, user);
        await manager.save(Device, device);
        await manager.save(Session, session);
      });
    } catch (error) {
      if (isUniqueViolation(error)) {
        throw new ConflictException('Username or device key is already registered');
      }
      throw error;
    }

    return this.toAuthResult(tokens, user, device);
  }

  async login(dto: LoginDto): Promise<AuthResult> {
    const user = await this.users
      .createQueryBuilder('user')
      .addSelect('user.passwordHash')
      .where('user.username = :username', { username: dto.username })
      .getOne();

    if (!user || !(await verifyPassword(dto.password, user.passwordHash))) {
      throw new UnauthorizedException('Invalid username or password');
    }

    let device = await this.devices.findOne({
      where: {
        userId: user.id,
        encryptionPublicKey: dto.encryptionPublicKey,
      },
    });

    if (device?.revokedAt) {
      throw new UnauthorizedException('This device key has been revoked');
    }
    if (device && device.signingPublicKey !== dto.signingPublicKey) {
      throw new UnauthorizedException('Device public key bundle does not match');
    }

    if (!device) {
      device = this.devices.create({
        id: randomUUID(),
        userId: user.id,
        name: dto.deviceName,
        platform: dto.platform,
        encryptionPublicKey: dto.encryptionPublicKey,
        signingPublicKey: dto.signingPublicKey,
        lastSeenAt: new Date(),
        revokedAt: null,
      });
    } else {
      device.name = dto.deviceName;
      device.platform = dto.platform;
      device.lastSeenAt = new Date();
    }

    const session = this.newSession(user.id, device.id);
    const tokens = await this.issueTokens(user.id, device.id, session.id);
    session.refreshTokenHash = sha256(tokens.refreshToken);

    try {
      await this.dataSource.transaction(async (manager) => {
        await manager.save(Device, device);
        await manager.save(Session, session);
      });
    } catch (error) {
      if (isUniqueViolation(error)) {
        throw new ConflictException('Device public keys are already in use');
      }
      throw error;
    }

    return this.toAuthResult(tokens, user, device);
  }

  async refresh(refreshToken: string): Promise<AuthResult> {
    const payload = await this.verifyRefreshToken(refreshToken);
    const tokenHash = sha256(refreshToken);

    return this.dataSource.transaction(async (manager) => {
      const session = await manager
        .getRepository(Session)
        .createQueryBuilder('session')
        .addSelect('session.refreshTokenHash')
        .where('session.id = :id', { id: payload.sessionId })
        .setLock('pessimistic_write')
        .getOne();

      if (
        !session ||
        session.revokedAt ||
        session.expiresAt.getTime() <= Date.now() ||
        session.userId !== payload.userId ||
        session.deviceId !== payload.deviceId ||
        !safeHashMatch(session.refreshTokenHash, tokenHash)
      ) {
        throw new UnauthorizedException('Refresh token is invalid or expired');
      }

      const [user, device] = await Promise.all([
        manager.findOneBy(User, { id: session.userId }),
        manager.findOneBy(Device, { id: session.deviceId }),
      ]);
      if (!user || !device || device.revokedAt || device.userId !== user.id) {
        throw new UnauthorizedException('Device is no longer active');
      }

      const tokens = await this.issueTokens(user.id, device.id, session.id);
      session.refreshTokenHash = sha256(tokens.refreshToken);
      session.lastUsedAt = new Date();
      session.expiresAt = this.refreshExpiry();
      await manager.save(Session, session);
      return this.toAuthResult(tokens, user, device);
    });
  }

  /**
   * Confirms the signed-in user's password (the client derives its backup
   * key from it). A wrong password is 403, not 401: clients treat 401 as an
   * expired session and would sign the user out.
   */
  async verifyPassword(principal: AccessPrincipal, password: string): Promise<void> {
    const user = await this.users
      .createQueryBuilder('user')
      .addSelect('user.passwordHash')
      .where('user.id = :id', { id: principal.userId })
      .getOne();
    if (!user || !(await verifyPassword(password, user.passwordHash))) {
      throw new ForbiddenException('Password is incorrect');
    }
  }

  async logout(principal: AccessPrincipal): Promise<void> {
    await this.sessions.update(
      { id: principal.sessionId, userId: principal.userId },
      { revokedAt: new Date() },
    );
    this.publisher.disconnectSession(principal.sessionId);
  }

  async authenticateAccessToken(token: string): Promise<AccessPrincipal> {
    let payload: TokenPayload;
    try {
      payload = await this.jwtService.verifyAsync<TokenPayload>(token, {
        secret: this.config.getOrThrow<string>('JWT_ACCESS_SECRET'),
      });
    } catch {
      throw new UnauthorizedException('Access token is invalid or expired');
    }

    if (!this.isPayload(payload, 'access')) {
      throw new UnauthorizedException('Access token payload is invalid');
    }
    const principal: AccessPrincipal = {
      userId: payload.userId,
      deviceId: payload.deviceId,
      sessionId: payload.sessionId,
      accessTokenExpiresAt: payload.exp * 1000,
    };
    await this.assertPrincipalActive(principal);
    return principal;
  }

  async assertPrincipalActive(principal: AccessPrincipal): Promise<void> {
    const [session, device] = await Promise.all([
      this.sessions.findOne({ where: { id: principal.sessionId } }),
      this.devices.findOne({ where: { id: principal.deviceId } }),
    ]);
    if (
      principal.accessTokenExpiresAt <= Date.now() ||
      !session ||
      session.revokedAt ||
      session.expiresAt.getTime() <= Date.now() ||
      session.userId !== principal.userId ||
      session.deviceId !== principal.deviceId ||
      !device ||
      device.revokedAt ||
      device.userId !== principal.userId
    ) {
      throw new UnauthorizedException('Session or device is no longer active');
    }
  }

  private newSession(userId: string, deviceId: string): Session {
    return this.sessions.create({
      id: randomUUID(),
      userId,
      deviceId,
      refreshTokenHash: '0'.repeat(64),
      expiresAt: this.refreshExpiry(),
      lastUsedAt: null,
      revokedAt: null,
    });
  }

  private refreshExpiry(): Date {
    const days = this.config.getOrThrow<number>('REFRESH_TOKEN_TTL_DAYS');
    return new Date(Date.now() + days * 86_400_000);
  }

  private async issueTokens(
    userId: string,
    deviceId: string,
    sessionId: string,
  ): Promise<{ accessToken: string; refreshToken: string; expiresIn: number }> {
    const expiresIn = parseDurationSeconds(
      this.config.getOrThrow<string>('ACCESS_TOKEN_TTL'),
    );
    const base = { sub: userId, userId, deviceId, sessionId };
    const refreshExpiresIn =
      this.config.getOrThrow<number>('REFRESH_TOKEN_TTL_DAYS') * 86_400;
    const [accessToken, refreshToken] = await Promise.all([
      this.jwtService.signAsync(
        { ...base, jti: randomUUID(), type: 'access' satisfies TokenPayload['type'] },
        {
          secret: this.config.getOrThrow<string>('JWT_ACCESS_SECRET'),
          expiresIn,
        },
      ),
      this.jwtService.signAsync(
        { ...base, jti: randomUUID(), type: 'refresh' satisfies TokenPayload['type'] },
        {
          secret: this.config.getOrThrow<string>('JWT_REFRESH_SECRET'),
          expiresIn: refreshExpiresIn,
        },
      ),
    ]);
    return { accessToken, refreshToken, expiresIn };
  }

  private async verifyRefreshToken(token: string): Promise<TokenPayload> {
    let payload: TokenPayload;
    try {
      payload = await this.jwtService.verifyAsync<TokenPayload>(token, {
        secret: this.config.getOrThrow<string>('JWT_REFRESH_SECRET'),
      });
    } catch {
      throw new UnauthorizedException('Refresh token is invalid or expired');
    }
    if (!this.isPayload(payload, 'refresh')) {
      throw new UnauthorizedException('Refresh token payload is invalid');
    }
    return payload;
  }

  private isPayload(
    payload: TokenPayload,
    expectedType: TokenPayload['type'],
  ): boolean {
    return (
      payload?.type === expectedType &&
      payload.sub === payload.userId &&
      UUID_V4.test(payload.userId) &&
      UUID_V4.test(payload.deviceId) &&
      UUID_V4.test(payload.sessionId) &&
      UUID_V4.test(payload.jti) &&
      Number.isSafeInteger(payload.exp) &&
      payload.exp > 0
    );
  }

  private toAuthResult(
    tokens: { accessToken: string; refreshToken: string; expiresIn: number },
    user: User,
    device: Device,
  ): AuthResult {
    return {
      accessToken: tokens.accessToken,
      refreshToken: tokens.refreshToken,
      accessTokenExpiresIn: tokens.expiresIn,
      user: {
        id: user.id,
        username: user.username,
        displayName: user.displayName,
        avatarVersion: user.avatarVersion,
      },
      device: {
        id: device.id,
        name: device.name,
        platform: device.platform,
      },
    };
  }
}
