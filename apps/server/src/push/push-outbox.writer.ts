import { Injectable } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { randomUUID } from 'node:crypto';
import type { EntityManager } from 'typeorm';
import {
  MessageKind,
  PushOutbox,
  PushOutboxKind,
  PushOutboxStatus,
} from '../database/entities';

interface MessagePushInput {
  messageId: string;
  conversationId: string;
  senderUserId: string;
  recipientUserId: string;
  kind: MessageKind;
}

@Injectable()
export class PushOutboxWriter {
  constructor(private readonly config: ConfigService) {}

  async enqueueMessageNew(
    manager: EntityManager,
    input: MessagePushInput,
  ): Promise<void> {
    if (!this.config.getOrThrow<boolean>('FCM_ENABLED')) {
      return;
    }
    const row = manager.create(PushOutbox, {
      id: randomUUID(),
      kind: PushOutboxKind.MESSAGE_NEW,
      aggregateId: input.messageId,
      recipientUserId: input.recipientUserId,
      payload: {
        type: 'MESSAGE_NEW',
        version: '1',
        messageId: input.messageId,
        conversationId: input.conversationId,
        senderUserId: input.senderUserId,
        kind: input.kind,
      },
      status: PushOutboxStatus.PENDING,
      attempts: 0,
      availableAt: new Date(),
      lockedAt: null,
      lastErrorCode: null,
    });
    await manager.save(PushOutbox, row);
  }
}
