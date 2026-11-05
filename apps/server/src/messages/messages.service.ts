import {
  BadRequestException,
  ConflictException,
  ForbiddenException,
  Injectable,
  Logger,
} from '@nestjs/common';
import { InjectRepository } from '@nestjs/typeorm';
import { randomUUID } from 'node:crypto';
import { DataSource, In, IsNull, Repository } from 'typeorm';
import type { AccessPrincipal } from '../common/auth-context';
import {
  Conversation,
  ConversationMember,
  ConversationType,
  Device,
  Message,
  MessageEnvelope,
  MessageReceipt,
} from '../database/entities';
import { PushOutboxWriter } from '../push/push-outbox.writer';
import { RealtimePublisher } from '../realtime/realtime-publisher.module';
import {
  MessageReceiptUpdateStatus,
  type ListMessagesQueryDto,
  type SendMessageDto,
  type UpdateMessageReceiptsDto,
} from './messages.dto';

interface MessageCursor {
  createdAt: string;
  id: string;
}

interface ReceiptView {
  status: 'SENT' | 'DELIVERED' | 'READ';
  deliveredAt: Date | null;
  readAt: Date | null;
  /** Only on the sender's own messages in GROUP conversations. */
  readCount?: number;
  recipientCount?: number;
}

interface ReceiptEventItem extends ReceiptView {
  messageId: string;
}

interface ReceiptEventPayload {
  conversationId: string;
  recipientUserId: string;
  receipts: ReceiptEventItem[];
}

interface UnreadSummary {
  totalUnreadCount: number;
  conversations: Array<{ conversationId: string; unreadCount: number }>;
}

const UUID_V4 =
  /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

function isUniqueViolation(error: unknown): boolean {
  return (
    typeof error === 'object' &&
    error !== null &&
    'code' in error &&
    (error as { code?: unknown }).code === '23505'
  );
}

function encodeCursor(message: Message): string {
  const cursor: MessageCursor = {
    createdAt: message.createdAt.toISOString(),
    id: message.id,
  };
  return Buffer.from(JSON.stringify(cursor), 'utf8').toString('base64url');
}

function decodeCursor(value: string): MessageCursor {
  try {
    const parsed = JSON.parse(
      Buffer.from(value, 'base64url').toString('utf8'),
    ) as Partial<MessageCursor>;
    const date = new Date(parsed.createdAt ?? '');
    if (
      !parsed.createdAt ||
      !parsed.id ||
      !UUID_V4.test(parsed.id) ||
      Number.isNaN(date.getTime()) ||
      date.toISOString() !== parsed.createdAt
    ) {
      throw new Error('invalid cursor');
    }
    return { createdAt: parsed.createdAt, id: parsed.id };
  } catch {
    throw new BadRequestException('Message cursor is invalid');
  }
}

@Injectable()
export class MessagesService {
  private readonly logger = new Logger(MessagesService.name);

  constructor(
    private readonly dataSource: DataSource,
    private readonly publisher: RealtimePublisher,
    private readonly outboxWriter: PushOutboxWriter,
    @InjectRepository(Message)
    private readonly messages: Repository<Message>,
    @InjectRepository(MessageEnvelope)
    private readonly envelopes: Repository<MessageEnvelope>,
    @InjectRepository(MessageReceipt)
    private readonly receipts: Repository<MessageReceipt>,
    @InjectRepository(ConversationMember)
    private readonly members: Repository<ConversationMember>,
    @InjectRepository(Conversation)
    private readonly conversations: Repository<Conversation>,
    @InjectRepository(Device)
    private readonly devices: Repository<Device>,
  ) {}

  async send(principal: AccessPrincipal, dto: SendMessageDto): Promise<object> {
    const senderDevice = await this.devices.findOneBy({
      id: principal.deviceId,
      userId: principal.userId,
      revokedAt: IsNull(),
    });
    if (!senderDevice) {
      throw new ForbiddenException('Sending device is not active');
    }

    const [conversation, memberships] = await Promise.all([
      this.conversations.findOneBy({ id: dto.conversationId }),
      this.members.find({
        where: { conversationId: dto.conversationId },
        order: { userId: 'ASC' },
      }),
    ]);
    if (
      !conversation ||
      !memberships.some((member) => member.userId === principal.userId) ||
      (conversation.type === ConversationType.DIRECT && memberships.length !== 2)
    ) {
      throw new ForbiddenException('Conversation membership is required');
    }
    const memberIds = memberships.map((member) => member.userId);
    const recipientUserIds = memberIds.filter(
      (userId) => userId !== principal.userId,
    );
    const activeDevices = await this.devices.findBy({
      userId: In(memberIds),
      revokedAt: IsNull(),
    });
    const requiredDeviceIds = new Set(activeDevices.map((device) => device.id));
    const submittedDeviceIds = dto.envelopes.map(
      (envelope) => envelope.recipientDeviceId,
    );
    const submittedSet = new Set(submittedDeviceIds);

    if (submittedSet.size !== submittedDeviceIds.length) {
      throw new BadRequestException('Envelope recipient devices must be unique');
    }
    if (
      submittedSet.size !== requiredDeviceIds.size ||
      [...submittedSet].some((deviceId) => !requiredDeviceIds.has(deviceId))
    ) {
      // Clients match the "Envelopes must cover every active device" prefix to
      // detect a device-set race and retry once with a fresh device list.
      throw new BadRequestException(
        'Envelopes must cover every active device of all conversation members',
      );
    }

    let result: { message: Message; receipts: MessageReceipt[] };
    try {
      result = await this.dataSource.transaction(async (manager) => {
        const message = manager.create(Message, {
          id: randomUUID(),
          clientMessageId: dto.clientMessageId,
          conversationId: dto.conversationId,
          senderUserId: principal.userId,
          senderDeviceId: principal.deviceId,
          kind: dto.kind,
          encryptedPayload: dto.encryptedPayload,
          signature: dto.signature,
          protocolVersion: dto.protocolVersion,
        });
        await manager.save(Message, message);
        await manager.save(
          MessageEnvelope,
          dto.envelopes.map((envelope) =>
            manager.create(MessageEnvelope, {
              messageId: message.id,
              recipientDeviceId: envelope.recipientDeviceId,
              wrappedKey: envelope.wrappedKey,
            }),
          ),
        );

        const receipts = recipientUserIds.map((recipientUserId) =>
          manager.create(MessageReceipt, {
            id: randomUUID(),
            messageId: message.id,
            recipientUserId,
            deliveredAt: null,
            readAt: null,
          }),
        );
        if (receipts.length > 0) {
          await manager.save(MessageReceipt, receipts);
        }
        for (const recipientUserId of recipientUserIds) {
          await this.outboxWriter.enqueueMessageNew(manager, {
            messageId: message.id,
            conversationId: message.conversationId,
            senderUserId: message.senderUserId,
            recipientUserId,
            kind: message.kind,
          });
        }
        await manager.update(
          Conversation,
          { id: dto.conversationId },
          { updatedAt: new Date() },
        );
        return { message, receipts };
      });
    } catch (error) {
      if (isUniqueViolation(error)) {
        throw new ConflictException('clientMessageId has already been used');
      }
      throw error;
    }

    const notification = {
      id: result.message.id,
      clientMessageId: result.message.clientMessageId,
      conversationId: result.message.conversationId,
      senderUserId: result.message.senderUserId,
      senderDeviceId: result.message.senderDeviceId,
      kind: result.message.kind,
      protocolVersion: result.message.protocolVersion,
      createdAt: result.message.createdAt,
    };
    this.publisher.messageCreated(memberIds, notification);
    await this.publishUnreadForUsers(
      recipientUserIds,
      result.message.conversationId,
    ).catch(() => {
      this.logger.warn('Could not publish unread counts after message commit');
    });

    const ownEnvelope = dto.envelopes.find(
      (envelope) => envelope.recipientDeviceId === principal.deviceId,
    );
    return this.view(
      result.message,
      ownEnvelope?.wrappedKey ?? null,
      senderDevice,
      conversation.type === ConversationType.GROUP
        ? this.groupReceiptView(result.receipts)
        : this.receiptView(result.receipts[0] ?? null),
    );
  }

  async list(
    principal: AccessPrincipal,
    query: ListMessagesQueryDto,
  ): Promise<{ items: object[]; nextCursor: string | null }> {
    const [membership, conversation] = await Promise.all([
      this.members.findOneBy({
        conversationId: query.conversationId,
        userId: principal.userId,
      }),
      this.conversations.findOneBy({ id: query.conversationId }),
    ]);
    if (!membership || !conversation) {
      throw new ForbiddenException('Conversation membership is required');
    }
    const isGroup = conversation.type === ConversationType.GROUP;

    const cursor = query.cursor ? decodeCursor(query.cursor) : undefined;
    const builder = this.messages
      .createQueryBuilder('message')
      .where('message.conversationId = :conversationId', {
        conversationId: query.conversationId,
      })
      // Members never see history from before they joined: those messages
      // carry no envelope for their devices and could not be decrypted anyway.
      .andWhere('message.createdAt >= :joinedAt', {
        joinedAt: membership.joinedAt,
      });
    if (cursor) {
      builder.andWhere(
        '(message.createdAt < :createdAt OR (message.createdAt = :createdAt AND message.id < :cursorId))',
        { createdAt: cursor.createdAt, cursorId: cursor.id },
      );
    }
    const rows = await builder
      .orderBy('message.createdAt', 'DESC')
      .addOrderBy('message.id', 'DESC')
      .take(query.limit + 1)
      .getMany();
    const hasMore = rows.length > query.limit;
    const page = hasMore ? rows.slice(0, query.limit) : rows;
    if (page.length === 0) {
      return { items: [], nextCursor: null };
    }

    const messageIds = page.map((message) => message.id);
    const senderDeviceIds = [
      ...new Set(page.map((message) => message.senderDeviceId)),
    ];
    const [envelopes, senderDevices, receipts] = await Promise.all([
      this.envelopes.findBy({
        messageId: In(messageIds),
        recipientDeviceId: principal.deviceId,
      }),
      this.devices.findBy({ id: In(senderDeviceIds) }),
      this.receipts.findBy({ messageId: In(messageIds) }),
    ]);
    const envelopeByMessage = new Map(
      envelopes.map((envelope) => [envelope.messageId, envelope]),
    );
    const deviceById = new Map(senderDevices.map((device) => [device.id, device]));
    const receiptsByMessage = new Map<string, MessageReceipt[]>();
    for (const receipt of receipts) {
      const existing = receiptsByMessage.get(receipt.messageId) ?? [];
      existing.push(receipt);
      receiptsByMessage.set(receipt.messageId, existing);
    }

    return {
      items: page.map((message) => {
        const senderDevice = deviceById.get(message.senderDeviceId);
        if (!senderDevice) {
          throw new ConflictException('Sender device record is missing');
        }
        const messageReceipts = receiptsByMessage.get(message.id) ?? [];
        const mine = message.senderUserId === principal.userId;
        let receipt: ReceiptView;
        if (mine && isGroup) {
          receipt = this.groupReceiptView(messageReceipts);
        } else {
          receipt = this.receiptView(
            (mine
              ? messageReceipts.find(
                  (candidate) => candidate.recipientUserId !== principal.userId,
                )
              : messageReceipts.find(
                  (candidate) => candidate.recipientUserId === principal.userId,
                )) ?? null,
          );
        }
        return this.view(
          message,
          envelopeByMessage.get(message.id)?.wrappedKey ?? null,
          senderDevice,
          receipt,
        );
      }),
      nextCursor: hasMore ? encodeCursor(page[page.length - 1]!) : null,
    };
  }

  async updateReceipts(
    principal: AccessPrincipal,
    dto: UpdateMessageReceiptsDto,
  ): Promise<ReceiptEventPayload> {
    const transactionResult = await this.dataSource.transaction(async (manager) => {
      const messages = await manager
        .getRepository(Message)
        .createQueryBuilder('message')
        .where('message.id IN (:...messageIds)', { messageIds: dto.messageIds })
        .orderBy('message.id', 'ASC')
        .setLock('pessimistic_write')
        .getMany();
      if (
        messages.length !== dto.messageIds.length ||
        messages.some(
          (message) =>
            message.conversationId !== dto.conversationId ||
            message.senderUserId === principal.userId,
        )
      ) {
        throw new ForbiddenException(
          'Only received messages from the specified conversation can be acknowledged',
        );
      }

      const receipts = await manager
        .getRepository(MessageReceipt)
        .createQueryBuilder('receipt')
        .where('receipt.messageId IN (:...messageIds)', {
          messageIds: dto.messageIds,
        })
        .andWhere('receipt.recipientUserId = :recipientUserId', {
          recipientUserId: principal.userId,
        })
        .orderBy('receipt.messageId', 'ASC')
        .setLock('pessimistic_write')
        .getMany();
      if (receipts.length !== dto.messageIds.length) {
        throw new ForbiddenException(
          'Only the intended recipient can acknowledge messages',
        );
      }

      const now = new Date();
      let changed = false;
      for (const receipt of receipts) {
        if (!receipt.deliveredAt) {
          receipt.deliveredAt = now;
          changed = true;
        }
        if (
          dto.status === MessageReceiptUpdateStatus.READ &&
          !receipt.readAt
        ) {
          receipt.readAt = now;
          changed = true;
        }
      }
      if (changed) {
        await manager.save(MessageReceipt, receipts);
      }
      return { messages, receipts };
    });

    const receiptByMessageId = new Map(
      transactionResult.receipts.map((receipt) => [receipt.messageId, receipt]),
    );
    const payload: ReceiptEventPayload = {
      conversationId: dto.conversationId,
      recipientUserId: principal.userId,
      receipts: dto.messageIds.map((messageId) => ({
        messageId,
        ...this.receiptView(receiptByMessageId.get(messageId) ?? null),
      })),
    };
    const targetUserIds = [
      principal.userId,
      ...transactionResult.messages.map((message) => message.senderUserId),
    ];
    this.publisher.messageReceiptsUpdated(targetUserIds, payload);
    await this.publishUnreadForUsers(
      [principal.userId],
      dto.conversationId,
    ).catch(() => {
      this.logger.warn('Could not publish unread counts after receipt commit');
    });
    return payload;
  }

  async unread(userId: string): Promise<UnreadSummary> {
    const rows = await this.receipts
      .createQueryBuilder('receipt')
      .innerJoin('receipt.message', 'message')
      .select('message.conversationId', 'conversationId')
      .addSelect('COUNT(receipt.id)', 'unreadCount')
      .where('receipt.recipientUserId = :userId', { userId })
      .andWhere('receipt.readAt IS NULL')
      .groupBy('message.conversationId')
      .orderBy('message.conversationId', 'ASC')
      .getRawMany<{ conversationId: string; unreadCount: string }>();
    const conversations = rows.map((row) => ({
      conversationId: row.conversationId,
      unreadCount: Number(row.unreadCount),
    }));
    return {
      totalUnreadCount: conversations.reduce(
        (total, conversation) => total + conversation.unreadCount,
        0,
      ),
      conversations,
    };
  }

  private async publishUnreadForUsers(
    userIds: string[],
    conversationId: string,
  ): Promise<void> {
    for (const userId of new Set(userIds)) {
      const summary = await this.unread(userId);
      const unreadCount =
        summary.conversations.find(
          (conversation) => conversation.conversationId === conversationId,
        )?.unreadCount ?? 0;
      this.publisher.unreadChanged(userId, {
        conversationId,
        unreadCount,
        totalUnreadCount: summary.totalUnreadCount,
      });
    }
  }

  private view(
    message: Message,
    wrappedKey: string | null,
    senderDevice: Device,
    receipt: ReceiptView,
  ): object {
    return {
      id: message.id,
      clientMessageId: message.clientMessageId,
      conversationId: message.conversationId,
      senderUserId: message.senderUserId,
      kind: message.kind,
      encryptedPayload: message.encryptedPayload,
      signature: message.signature,
      protocolVersion: message.protocolVersion,
      createdAt: message.createdAt,
      wrappedKey,
      receipt,
      senderDevice: {
        id: senderDevice.id,
        userId: senderDevice.userId,
        encryptionPublicKey: senderDevice.encryptionPublicKey,
        signingPublicKey: senderDevice.signingPublicKey,
        revokedAt: senderDevice.revokedAt,
      },
    };
  }

  private receiptView(receipt: MessageReceipt | null): ReceiptView {
    return {
      status: receipt?.readAt
        ? 'READ'
        : receipt?.deliveredAt
          ? 'DELIVERED'
          : 'SENT',
      deliveredAt: receipt?.deliveredAt ?? null,
      readAt: receipt?.readAt ?? null,
    };
  }

  /** Sender-side summary for circle messages: one receipt row per member. */
  private groupReceiptView(receipts: readonly MessageReceipt[]): ReceiptView {
    const recipientCount = receipts.length;
    const readCount = receipts.filter((receipt) => receipt.readAt).length;
    const deliveredCount = receipts.filter((receipt) => receipt.deliveredAt).length;
    return {
      status:
        recipientCount > 0 && readCount === recipientCount
          ? 'READ'
          : recipientCount > 0 && deliveredCount === recipientCount
            ? 'DELIVERED'
            : 'SENT',
      deliveredAt: null,
      readAt: null,
      readCount,
      recipientCount,
    };
  }
}
