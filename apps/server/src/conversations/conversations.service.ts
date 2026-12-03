import {
  BadRequestException,
  ConflictException,
  ForbiddenException,
  Injectable,
  NotFoundException,
} from '@nestjs/common';
import { InjectRepository } from '@nestjs/typeorm';
import { randomUUID } from 'node:crypto';
import { In, Repository } from 'typeorm';
import { userPairKey } from '../common/pairs';
import {
  Circle,
  Conversation,
  ConversationMember,
  ConversationType,
  FriendRemark,
  Friendship,
  FriendshipStatus,
  Message,
  MessageReceipt,
  User,
} from '../database/entities';

function isUniqueViolation(error: unknown): boolean {
  return (
    typeof error === 'object' &&
    error !== null &&
    'code' in error &&
    (error as { code?: unknown }).code === '23505'
  );
}

@Injectable()
export class ConversationsService {
  constructor(
    @InjectRepository(Conversation)
    private readonly conversations: Repository<Conversation>,
    @InjectRepository(ConversationMember)
    private readonly members: Repository<ConversationMember>,
    @InjectRepository(Friendship)
    private readonly friendships: Repository<Friendship>,
    @InjectRepository(FriendRemark)
    private readonly remarks: Repository<FriendRemark>,
    @InjectRepository(User)
    private readonly users: Repository<User>,
    @InjectRepository(Message)
    private readonly messages: Repository<Message>,
    @InjectRepository(MessageReceipt)
    private readonly receipts: Repository<MessageReceipt>,
    @InjectRepository(Circle)
    private readonly circles: Repository<Circle>,
  ) {}

  async createOrGet(userId: string, friendUserId: string): Promise<object> {
    if (userId === friendUserId) {
      throw new BadRequestException('A direct conversation needs another user');
    }
    const directKey = userPairKey(userId, friendUserId);
    const friendship = await this.friendships.findOneBy({
      pairKey: directKey,
      status: FriendshipStatus.ACCEPTED,
    });
    if (!friendship) {
      throw new ForbiddenException('Direct conversations require friendship');
    }

    let conversation = await this.conversations.findOneBy({ directKey });
    if (!conversation) {
      try {
        conversation = await this.conversations.manager.transaction(
          async (manager) => {
            const created = manager.create(Conversation, {
              id: randomUUID(),
              type: ConversationType.DIRECT,
              directKey,
            });
            await manager.save(Conversation, created);
            await manager.save(ConversationMember, [
              manager.create(ConversationMember, {
                conversationId: created.id,
                userId,
              }),
              manager.create(ConversationMember, {
                conversationId: created.id,
                userId: friendUserId,
              }),
            ]);
            return created;
          },
        );
      } catch (error) {
        if (!isUniqueViolation(error)) {
          throw error;
        }
        conversation = await this.conversations.findOneBy({ directKey });
        if (!conversation) {
          throw new ConflictException('Could not create direct conversation');
        }
      }
    }

    const unread = await this.unreadCounts(userId, [conversation.id]);
    return this.detail(conversation, userId, unread.get(conversation.id) ?? 0);
  }

  async list(userId: string): Promise<object[]> {
    const memberships = await this.members.findBy({ userId });
    if (memberships.length === 0) {
      return [];
    }
    const conversationIds = memberships.map(
      (member) => member.conversationId,
    );
    const [conversations, unread] = await Promise.all([
      this.conversations.findBy({ id: In(conversationIds) }),
      this.unreadCounts(userId, conversationIds),
    ]);
    const result = await Promise.all(
      conversations.map((conversation) =>
        this.detail(
          conversation,
          userId,
          unread.get(conversation.id) ?? 0,
        ),
      ),
    );
    return result.sort((left, right) => {
      const leftConversation = left as {
        lastMessage: { createdAt: Date } | null;
        updatedAt: Date;
      };
      const rightConversation = right as {
        lastMessage: { createdAt: Date } | null;
        updatedAt: Date;
      };
      const leftTime = (
        leftConversation.lastMessage?.createdAt ?? leftConversation.updatedAt
      ).getTime();
      const rightTime = (
        rightConversation.lastMessage?.createdAt ?? rightConversation.updatedAt
      ).getTime();
      return rightTime - leftTime;
    });
  }

  async assertMember(userId: string, conversationId: string): Promise<void> {
    if (!(await this.members.exists({ where: { userId, conversationId } }))) {
      throw new ForbiddenException('Conversation membership is required');
    }
  }

  async getDirectMemberIds(conversationId: string): Promise<[string, string]> {
    const conversation = await this.conversations.findOneBy({ id: conversationId });
    if (!conversation || conversation.type !== ConversationType.DIRECT) {
      throw new NotFoundException('Direct conversation not found');
    }
    const memberships = await this.members.find({
      where: { conversationId },
      order: { userId: 'ASC' },
    });
    if (memberships.length !== 2) {
      throw new ConflictException('Direct conversation membership is invalid');
    }
    return [memberships[0]!.userId, memberships[1]!.userId];
  }

  async assertCallParticipants(
    conversationId: string,
    callerUserId: string,
    targetUserId: string,
  ): Promise<void> {
    if (callerUserId === targetUserId) {
      throw new BadRequestException('Call target must be the other member');
    }
    const members = await this.getDirectMemberIds(conversationId);
    if (!members.includes(callerUserId) || !members.includes(targetUserId)) {
      throw new ForbiddenException('Caller and target must belong to the conversation');
    }
  }

  private async unreadCounts(
    userId: string,
    conversationIds: string[],
  ): Promise<Map<string, number>> {
    if (conversationIds.length === 0) {
      return new Map();
    }
    const rows = await this.receipts
      .createQueryBuilder('receipt')
      .innerJoin('receipt.message', 'message')
      .select('message.conversationId', 'conversationId')
      .addSelect('COUNT(receipt.id)', 'unreadCount')
      .innerJoin(
        ConversationMember,
        'member',
        'member.conversationId = message.conversationId AND member.userId = :userId',
        { userId },
      )
      .where('receipt.recipientUserId = :userId', { userId })
      .andWhere('receipt.readAt IS NULL')
      .andWhere('message.recalledAt IS NULL')
      .andWhere('message.deletedAt IS NULL')
      .andWhere('(member.clearedAt IS NULL OR message.createdAt > member.clearedAt)')
      .andWhere(
        'NOT EXISTS (SELECT 1 FROM message_hides hide WHERE hide.message_id = message.id AND hide.user_id = :userId)',
      )
      .andWhere('message.conversationId IN (:...conversationIds)', {
        conversationIds,
      })
      .groupBy('message.conversationId')
      .getRawMany<{ conversationId: string; unreadCount: string }>();
    return new Map(
      rows.map((row) => [row.conversationId, Number(row.unreadCount)]),
    );
  }

  /** Newest message this member can still see (respects join, clear, deletes). */
  private latestVisibleMessage(
    conversationId: string,
    member: ConversationMember,
  ): Promise<Message | null> {
    const builder = this.messages
      .createQueryBuilder('message')
      .where('message.conversationId = :conversationId', { conversationId })
      .andWhere('message.createdAt >= :joinedAt', { joinedAt: member.joinedAt })
      .andWhere('message.deletedAt IS NULL')
      .andWhere(
        'NOT EXISTS (SELECT 1 FROM message_hides hide WHERE hide.message_id = message.id AND hide.user_id = :viewerId)',
        { viewerId: member.userId },
      );
    if (member.clearedAt) {
      builder.andWhere('message.createdAt > :clearedAt', { clearedAt: member.clearedAt });
    }
    return builder
      .orderBy('message.createdAt', 'DESC')
      .addOrderBy('message.id', 'DESC')
      .getOne();
  }

  private lastMessageView(last: Message | null): object | null {
    return last
      ? {
          id: last.id,
          clientMessageId: last.clientMessageId,
          senderUserId: last.senderUserId,
          kind: last.kind,
          protocolVersion: last.protocolVersion,
          createdAt: last.createdAt,
          recalledAt: last.recalledAt ?? null,
        }
      : null;
  }

  private async groupDetail(
    conversation: Conversation,
    currentUserId: string,
    unreadCount: number,
  ): Promise<object> {
    const [circle, membership, memberCount, last] = await Promise.all([
      this.circles.findOneBy({ conversationId: conversation.id }),
      this.members.findOneBy({
        conversationId: conversation.id,
        userId: currentUserId,
      }),
      this.members.countBy({ conversationId: conversation.id }),
      this.members
        .findOneBy({ conversationId: conversation.id, userId: currentUserId })
        .then((member) =>
          member ? this.latestVisibleMessage(conversation.id, member) : null,
        ),
    ]);
    if (!circle || !membership) {
      throw new ForbiddenException('Conversation membership is invalid');
    }
    const visibleLast = last;
    return {
      id: conversation.id,
      type: conversation.type,
      otherUser: null,
      otherUserRemark: null,
      circle: {
        id: circle.id,
        name: circle.name,
        memberCount,
        role: membership.role,
      },
      lastMessage: this.lastMessageView(visibleLast),
      unreadCount,
      createdAt: conversation.createdAt,
      updatedAt: conversation.updatedAt,
    };
  }

  private async detail(
    conversation: Conversation,
    currentUserId: string,
    unreadCount: number,
  ): Promise<object> {
    if (conversation.type === ConversationType.GROUP) {
      return this.groupDetail(conversation, currentUserId, unreadCount);
    }
    const memberships = await this.members.findBy({
      conversationId: conversation.id,
    });
    const otherMembership = memberships.find(
      (member) => member.userId !== currentUserId,
    );
    if (!otherMembership) {
      throw new ForbiddenException('Conversation membership is invalid');
    }
    const ownMembership = memberships.find(
      (member) => member.userId === currentUserId,
    );
    const [other, last, friendship] = await Promise.all([
      this.users.findOneBy({ id: otherMembership.userId }),
      ownMembership
        ? this.latestVisibleMessage(conversation.id, ownMembership)
        : Promise.resolve(null),
      this.friendships.findOneBy({
        pairKey: conversation.directKey ?? '',
        status: FriendshipStatus.ACCEPTED,
      }),
    ]);
    if (!other) {
      throw new NotFoundException('Conversation participant not found');
    }
    const remark = friendship
      ? await this.remarks.findOneBy({
          friendshipId: friendship.id,
          ownerUserId: currentUserId,
        })
      : null;
    return {
      id: conversation.id,
      type: conversation.type,
      otherUser: {
        id: other.id,
        username: other.username,
        displayName: other.displayName,
        avatarVersion: other.avatarVersion,
      },
      otherUserRemark: remark?.remark ?? null,
      circle: null,
      lastMessage: this.lastMessageView(last),
      unreadCount,
      createdAt: conversation.createdAt,
      updatedAt: conversation.updatedAt,
    };
  }
}
