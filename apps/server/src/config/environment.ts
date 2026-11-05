const DEFAULT_MAX_ENCRYPTED_FILE_BYTES = 25 * 1024 * 1024;
const DEFAULT_MAX_AVATAR_BYTES = 2 * 1024 * 1024;
const SUPPORTED_ENVIRONMENTS = new Set(['development', 'test', 'production']);

function requiredString(
  values: Record<string, unknown>,
  key: string,
): string {
  const value = String(values[key] ?? '').trim();
  if (!value) {
    throw new Error(`${key} must be configured`);
  }
  return value;
}

function parseBoolean(value: unknown, fallback: boolean): boolean {
  if (value === undefined || value === null || value === '') {
    return fallback;
  }
  if (value === true || value === 'true') {
    return true;
  }
  if (value === false || value === 'false') {
    return false;
  }
  throw new Error('Boolean configuration values must be true or false');
}

function positiveInteger(value: unknown, fallback: number, key: string): number {
  if (value === undefined || value === null || value === '') {
    return fallback;
  }
  const parsed = Number(value);
  if (!Number.isSafeInteger(parsed) || parsed <= 0) {
    throw new Error(`${key} must be a positive integer`);
  }
  return parsed;
}

function validateUrl(value: string, protocols: string[], key: string): void {
  let parsed: URL;
  try {
    parsed = new URL(value);
  } catch {
    throw new Error(`${key} must be a valid URL`);
  }
  if (!protocols.includes(parsed.protocol)) {
    throw new Error(`${key} uses an unsupported protocol`);
  }
}

function isUnsafeProductionSecret(secret: string): boolean {
  return (
    secret.length < 32 ||
    /(replace|default|change[-_ ]?me|example|insecure|secret)/i.test(secret)
  );
}

function validateCanonicalBase64Key(value: string, key: string): void {
  const decoded = Buffer.from(value, 'base64');
  if (decoded.length !== 32 || decoded.toString('base64') !== value) {
    throw new Error(`${key} must be canonical Base64 encoding of exactly 32 bytes`);
  }
}

export function validateEnvironment(
  values: Record<string, unknown>,
): Record<string, unknown> {
  const nodeEnv = String(values.NODE_ENV ?? 'development').trim();
  if (!SUPPORTED_ENVIRONMENTS.has(nodeEnv)) {
    throw new Error('NODE_ENV must be development, test, or production');
  }

  const databaseUrl = requiredString(values, 'DATABASE_URL');
  const accessSecret = requiredString(values, 'JWT_ACCESS_SECRET');
  const refreshSecret = requiredString(values, 'JWT_REFRESH_SECRET');
  const synchronize = parseBoolean(values.DB_SYNCHRONIZE, false);
  const accessTokenTtl = String(values.ACCESS_TOKEN_TTL ?? '15m').trim();
  const accessTokenSeconds = parseDurationSeconds(accessTokenTtl);
  if (accessTokenSeconds > 86_400) {
    throw new Error('ACCESS_TOKEN_TTL cannot exceed 1 day');
  }

  validateUrl(databaseUrl, ['postgres:', 'postgresql:'], 'DATABASE_URL');
  if (accessSecret === refreshSecret) {
    throw new Error('JWT access and refresh secrets must be different');
  }

  if (nodeEnv === 'production') {
    if (isUnsafeProductionSecret(accessSecret)) {
      throw new Error('JWT_ACCESS_SECRET is unsafe for production');
    }
    if (isUnsafeProductionSecret(refreshSecret)) {
      throw new Error('JWT_REFRESH_SECRET is unsafe for production');
    }
    if (synchronize) {
      throw new Error('DB_SYNCHRONIZE=true is forbidden in production');
    }
  }

  const redisUrl = String(values.REDIS_URL ?? '').trim();
  if (redisUrl) {
    validateUrl(redisUrl, ['redis:', 'rediss:'], 'REDIS_URL');
  }

  const refreshDays = positiveInteger(
    values.REFRESH_TOKEN_TTL_DAYS,
    30,
    'REFRESH_TOKEN_TTL_DAYS',
  );
  if (refreshDays > 3650) {
    throw new Error('REFRESH_TOKEN_TTL_DAYS cannot exceed 3650');
  }

  const maxFileBytes = positiveInteger(
    values.MAX_ENCRYPTED_FILE_BYTES,
    DEFAULT_MAX_ENCRYPTED_FILE_BYTES,
    'MAX_ENCRYPTED_FILE_BYTES',
  );
  if (maxFileBytes > 2_147_483_647) {
    throw new Error('MAX_ENCRYPTED_FILE_BYTES exceeds the database size limit');
  }

  const maxAvatarBytes = positiveInteger(
    values.MAX_AVATAR_BYTES,
    DEFAULT_MAX_AVATAR_BYTES,
    'MAX_AVATAR_BYTES',
  );
  if (maxAvatarBytes > 20 * 1024 * 1024) {
    throw new Error('MAX_AVATAR_BYTES cannot exceed 20 MiB');
  }

  const friendInviteMaxTtlSeconds = positiveInteger(
    values.FRIEND_INVITE_MAX_TTL_SECONDS,
    900,
    'FRIEND_INVITE_MAX_TTL_SECONDS',
  );
  if (friendInviteMaxTtlSeconds < 60 || friendInviteMaxTtlSeconds > 86_400) {
    throw new Error('FRIEND_INVITE_MAX_TTL_SECONDS must be between 60 and 86400');
  }

  const fcmEnabled = parseBoolean(values.FCM_ENABLED, false);
  const publicAppUrl = String(values.PUBLIC_APP_URL ?? '').trim();
  if (publicAppUrl) {
    validateUrl(publicAppUrl, ['http:', 'https:'], 'PUBLIC_APP_URL');
    if (nodeEnv === 'production' && !publicAppUrl.startsWith('https://')) {
      throw new Error('PUBLIC_APP_URL must use HTTPS in production');
    }
  }
  const firebaseProjectId = String(values.FIREBASE_PROJECT_ID ?? '').trim();
  const pushEncryptionKey = String(
    values.PUSH_TOKEN_ENCRYPTION_KEY_BASE64 ?? '',
  ).trim();
  if (
    firebaseProjectId &&
    !/^[a-z0-9][a-z0-9.-]{0,127}$/i.test(firebaseProjectId)
  ) {
    throw new Error('FIREBASE_PROJECT_ID is invalid');
  }
  if (pushEncryptionKey) {
    validateCanonicalBase64Key(
      pushEncryptionKey,
      'PUSH_TOKEN_ENCRYPTION_KEY_BASE64',
    );
  }
  if (fcmEnabled) {
    if (!firebaseProjectId) {
      throw new Error('FIREBASE_PROJECT_ID must be configured when FCM is enabled');
    }
    if (!pushEncryptionKey) {
      throw new Error(
        'PUSH_TOKEN_ENCRYPTION_KEY_BASE64 must be configured when FCM is enabled',
      );
    }
  }

  const pushOutboxPollMs = positiveInteger(
    values.PUSH_OUTBOX_POLL_MS,
    5000,
    'PUSH_OUTBOX_POLL_MS',
  );
  if (pushOutboxPollMs < 250 || pushOutboxPollMs > 300_000) {
    throw new Error('PUSH_OUTBOX_POLL_MS must be between 250 and 300000');
  }
  const pushOutboxMaxAttempts = positiveInteger(
    values.PUSH_OUTBOX_MAX_ATTEMPTS,
    8,
    'PUSH_OUTBOX_MAX_ATTEMPTS',
  );
  if (pushOutboxMaxAttempts > 100) {
    throw new Error('PUSH_OUTBOX_MAX_ATTEMPTS cannot exceed 100');
  }

  const port = positiveInteger(values.PORT, 3000, 'PORT');
  if (port > 65_535) {
    throw new Error('PORT must be at most 65535');
  }
  const storagePath = String(
    values.FILE_STORAGE_PATH ?? './storage/encrypted',
  ).trim();
  if (!storagePath) {
    throw new Error('FILE_STORAGE_PATH cannot be empty');
  }
  const avatarStoragePath = String(
    values.AVATAR_STORAGE_PATH ?? './storage/avatars',
  ).trim();
  if (!avatarStoragePath) {
    throw new Error('AVATAR_STORAGE_PATH cannot be empty');
  }

  const corsOrigins = String(
    values.CORS_ORIGINS ?? 'http://localhost:8080',
  ).trim();
  const origins = corsOrigins.split(',').map((origin) => origin.trim());
  if (origins.some((origin) => !origin)) {
    throw new Error('CORS_ORIGINS must contain valid origins');
  }
  for (const origin of origins) {
    validateUrl(origin, ['http:', 'https:'], 'CORS_ORIGINS');
  }

  return {
    ...values,
    NODE_ENV: nodeEnv,
    DATABASE_URL: databaseUrl,
    DB_SYNCHRONIZE: synchronize,
    JWT_ACCESS_SECRET: accessSecret,
    JWT_REFRESH_SECRET: refreshSecret,
    ACCESS_TOKEN_TTL: accessTokenTtl,
    REFRESH_TOKEN_TTL_DAYS: refreshDays,
    REDIS_URL: redisUrl,
    FILE_STORAGE_PATH: storagePath,
    MAX_ENCRYPTED_FILE_BYTES: maxFileBytes,
    AVATAR_STORAGE_PATH: avatarStoragePath,
    MAX_AVATAR_BYTES: maxAvatarBytes,
    FRIEND_INVITE_MAX_TTL_SECONDS: friendInviteMaxTtlSeconds,
    FCM_ENABLED: fcmEnabled,
    PUBLIC_APP_URL: publicAppUrl || undefined,
    FIREBASE_PROJECT_ID: firebaseProjectId || undefined,
    PUSH_TOKEN_ENCRYPTION_KEY_BASE64: pushEncryptionKey || undefined,
    PUSH_OUTBOX_POLL_MS: pushOutboxPollMs,
    PUSH_OUTBOX_MAX_ATTEMPTS: pushOutboxMaxAttempts,
    PORT: port,
    CORS_ORIGINS: corsOrigins,
  };
}

export function parseDurationSeconds(value: string): number {
  const match = /^(\d+)([smhd])$/.exec(value);
  if (!match) {
    throw new Error('ACCESS_TOKEN_TTL must use a value such as 15m, 1h, or 1d');
  }
  const amount = Number(match[1]);
  const unit = match[2];
  const multiplier =
    unit === 's' ? 1 : unit === 'm' ? 60 : unit === 'h' ? 3600 : 86400;
  const seconds = amount * multiplier;
  if (!Number.isSafeInteger(seconds) || seconds <= 0) {
    throw new Error('ACCESS_TOKEN_TTL is outside the supported range');
  }
  return seconds;
}
