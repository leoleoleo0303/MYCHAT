import { Injectable, Logger } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { GoogleAuth } from 'google-auth-library';

const FCM_SCOPE = 'https://www.googleapis.com/auth/firebase.messaging';
const MAX_CONCURRENT_SENDS = 20;

export interface PushSendError {
  code: string;
}

export interface PushSendResponse {
  success: boolean;
  error?: PushSendError;
}

export interface PushBatchResponse {
  responses: PushSendResponse[];
}

@Injectable()
export class FirebaseMessagingService {
  private readonly logger = new Logger(FirebaseMessagingService.name);
  private readonly auth: GoogleAuth | null;
  private readonly projectId: string | null;
  private readonly publicAppUrl: string | null;

  constructor(config: ConfigService) {
    if (!config.getOrThrow<boolean>('FCM_ENABLED')) {
      this.auth = null;
      this.projectId = null;
      this.publicAppUrl = null;
      return;
    }

    this.projectId = config.getOrThrow<string>('FIREBASE_PROJECT_ID');
    this.publicAppUrl = config.get<string>('PUBLIC_APP_URL') ?? null;
    this.auth = new GoogleAuth({
      projectId: this.projectId,
      scopes: [FCM_SCOPE],
    });
    this.logger.log('Firebase Cloud Messaging HTTP v1 provider initialized');
  }

  get enabled(): boolean {
    return this.auth !== null && this.projectId !== null;
  }

  async send(
    tokens: string[],
    data: Record<string, string>,
  ): Promise<PushBatchResponse> {
    if (!this.auth || !this.projectId) {
      throw new Error('FCM provider is disabled');
    }
    const client = await this.auth.getClient();
    const responses: PushSendResponse[] = new Array(tokens.length);

    for (let offset = 0; offset < tokens.length; offset += MAX_CONCURRENT_SENDS) {
      const chunk = tokens.slice(offset, offset + MAX_CONCURRENT_SENDS);
      await Promise.all(
        chunk.map(async (token, index) => {
          const targetIndex = offset + index;
          try {
            await client.request({
              url:
                `https://fcm.googleapis.com/v1/projects/` +
                `${encodeURIComponent(this.projectId!)}/messages:send`,
              method: 'POST',
              data: {
                message: {
                  token,
                  data,
                  notification: {
                    title: 'MyWechat',
                    body: '收到一条新消息',
                  },
                  android: { priority: 'high' },
                  apns: {
                    headers: { 'apns-priority': '10' },
                    payload: { aps: { 'content-available': 1 } },
                  },
                  webpush: {
                    headers: { Urgency: 'high' },
                    ...(this.publicAppUrl
                      ? { fcm_options: { link: this.publicAppUrl } }
                      : {}),
                  },
                },
              },
              responseType: 'json',
            });
            responses[targetIndex] = { success: true };
          } catch (error) {
            responses[targetIndex] = {
              success: false,
              error: { code: this.mapErrorCode(error) },
            };
          }
        }),
      );
    }

    return { responses };
  }

  private mapErrorCode(error: unknown): string {
    const responseData =
      typeof error === 'object' && error !== null && 'response' in error
        ? (error as { response?: { data?: unknown; status?: number } }).response
        : undefined;
    const details = this.errorDetails(responseData?.data);
    if (details.has('UNREGISTERED')) {
      return 'messaging/registration-token-not-registered';
    }
    if (details.has('INVALID_ARGUMENT')) {
      return 'messaging/invalid-registration-token';
    }
    const status = this.errorStatus(responseData?.data);
    if (status) {
      return `fcm/${status.toLowerCase()}`;
    }
    return responseData?.status ? `fcm/http-${responseData.status}` : 'fcm/unknown';
  }

  private errorStatus(value: unknown): string | null {
    if (typeof value !== 'object' || value === null || !('error' in value)) {
      return null;
    }
    const nested = (value as { error?: unknown }).error;
    if (typeof nested !== 'object' || nested === null || !('status' in nested)) {
      return null;
    }
    const status = (nested as { status?: unknown }).status;
    return typeof status === 'string' ? status : null;
  }

  private errorDetails(value: unknown): Set<string> {
    const codes = new Set<string>();
    if (typeof value !== 'object' || value === null || !('error' in value)) {
      return codes;
    }
    const nested = (value as { error?: unknown }).error;
    if (typeof nested !== 'object' || nested === null || !('details' in nested)) {
      return codes;
    }
    const details = (nested as { details?: unknown }).details;
    if (!Array.isArray(details)) {
      return codes;
    }
    for (const detail of details) {
      if (typeof detail === 'object' && detail !== null && 'errorCode' in detail) {
        const code = (detail as { errorCode?: unknown }).errorCode;
        if (typeof code === 'string') {
          codes.add(code);
        }
      }
    }
    return codes;
  }
}
