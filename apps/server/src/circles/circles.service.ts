import {
  BadRequestException,
  ConflictException,
  ForbiddenException,
  Injectable,
  NotFoundException,
} from '@nestjs/common';
import { InjectRepository } from '@nestjs/typeorm';
import { randomUUID } from 'node:crypto';
import { DataSource, EntityManager, In, IsNull, MoreThanOrEqual, Repository } from 'typeorm';
import type { AccessPrincipal } from '../common/auth-context';
import { userPairKey } from '../common/pairs';
import {
  Circle,
  CircleComment,
  CircleJoinMode,
  CircleJoinRequest,
  CircleJoinRequestStatus,
  CirclePost,
  CirclePostEnvelope,
  CircleVisibility,
  Conversation,
  ConversationMember,
  ConversationRole,
  ConversationType,
  Device,
  Friendship,
  FriendshipStatus,
  User,
} from '../database/entities';
import { FilesService } from '../files/files.service';
import { RealtimePublisher } from '../realtime/realtime-publisher.module';
import type {
  CreateCircleCommentDto,
  CreateCircleDto,
  CreateCirclePostDto,
  CreateEncryptedCirclePostDto,
  CirclePostsQueryDto,
  CursorPageQueryDto,
  UpdateCircleDto,
} from './circles.dto';

/**
 * Every circle message is wrapped once per active member device, so the
 * member cap bounds envelope fan-out (see SendMessageDto.envelopes).
 */
export const MAX_CIRCLE_MEMBERS = 200;

const MANAGER_ROLES: readonly ConversationRole[] = [
  ConversationRole.OWNER,
  ConversationRole.ADMIN,
];

const ROLE_ORDER: Record<ConversationRole, number> = {
  [ConversationRole.OWNER]: 0,
  [ConversationRole.ADMIN]: 1,
  [ConversationRole.MEMBER]: 2,
};

const UUID_V4 =
  /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

interface PageCursor {
  createdAt: string;
  id: string;
}

interface PublicUserView {
  id: string;
  username: string;
  displayName: string;
  avatarVersion: number | null;
}

function isUniqueViolation(error: unknown): boolean {
  return (
    typeof error === 'object' &&
    error !== null &&
    'code' in error &&
    (error as { code?: unknown }).code === '23505'
  );
}

function encodeCursor(row: { createdAt: Date; id: string }): string {
  const cursor: PageCursor = { createdAt: row.createdAt.toISOString(), id: row.id };
  return Buffer.from(JSON.stringify(cursor), 'utf8').toString('base64url');
}

function decodeCursor(value: string): PageCursor {
  try {
    const parsed = JSON.parse(
      Buffer.from(value, 'base64url').toString('utf8'),
    ) as Partial<PageCursor>;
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
    throw new BadRequestException('Page cursor is invalid');
  }
}

@Injectable()
export class CirclesService {
  constructor(
    private readonly dataSource: DataSource,
    private readonly publisher: RealtimePublisher,
    private readonly files: FilesService,
    @InjectRepository(Circle)
    private readonly circles: Repository<Circle>,
    @InjectRepository(CirclePost)
    private readonly posts: Repository<CirclePost>,
    @InjectRepository(CircleComment)
    private readonly comments: Repository<CircleComment>,
    @InjectRepository(ConversationMember)
    private readonly members: Repository<ConversationMember>,
    @InjectRepository(User)
    private readonly users: Repository<User>,
    @InjectRepository(Friendship)
    private readonly friendships: Repository<Friendship>,
  ) {}

  // ---------------------------------------------------------------- circles

  async create(userId: string, dto: CreateCircleDto): Promise<object> {
    const circle = await this.dataSource.transaction(async (manager) => {
      const conversation = manager.create(Conversation, {
        id: randomUUID(),
        type: ConversationType.GROUP,
        directKey: null,
      });
      await manager.insert(Conversation, conversation);
      await manager.insert(ConversationMember, {
        id: randomUUID(),
        conversationId: conversation.id,
        userId,
        role: ConversationRole.OWNER,
        circleAccessLevel: 3,
      });
      const created = manager.create(Circle, {
        id: randomUUID(),
        conversationId: conversation.id,
        name: dto.name,
        description: dto.description ?? '',
        visibility: dto.visibility,
        joinMode: CircleJoinMode.OPEN,
        ownerUserId: userId,
      });
      await manager.insert(Circle, created);
      return created;
    });
    const saved = await this.requireCircle(circle.id);
    this.publisher.circleChanged([userId], {
      circleId: saved.id,
      conversationId: saved.conversationId,
    });
    return (await this.views(userId, [saved]))[0]!;
  }

  async search(userId: string, query: string | undefined): Promise<object[]> {
    const builder = this.circles
      .createQueryBuilder('circle')
      .where('circle.visibility = :visibility', {
        visibility: CircleVisibility.PUBLIC,
      });
    if (query) {
      builder.andWhere(
        '(strpos(lower(circle.name), lower(:query)) > 0 OR strpos(lower(circle.description), lower(:query)) > 0)',
        { query },
      );
    }
    const rows = await builder
      .orderBy('circle.createdAt', 'DESC')
      .addOrderBy('circle.id', 'DESC')
      .take(30)
      .getMany();
    return this.views(userId, rows);
  }

  async mine(userId: string): Promise<object[]> {
    const memberships = await this.members.findBy({ userId });
    if (memberships.length === 0) {
      return [];
    }
    const rows = await this.circles.findBy({
      conversationId: In(memberships.map((member) => member.conversationId)),
    });
    rows.sort((left, right) => right.updatedAt.getTime() - left.updatedAt.getTime());
    return this.views(userId, rows);
  }

  async get(userId: string, circleId: string): Promise<object> {
    const circle = await this.requireCircle(circleId);
    const membership = await this.membershipOf(circle, userId);
    if (circle.visibility === CircleVisibility.PRIVATE && !membership) {
      // Private circles are invisible to non-members.
      throw new NotFoundException('Circle not found');
    }
    return (await this.views(userId, [circle]))[0]!;
  }

  async update(
    userId: string,
    circleId: string,
    dto: UpdateCircleDto,
  ): Promise<object> {
    const circle = await this.requireCircle(circleId);
    await this.requireRole(circle, userId, MANAGER_ROLES);
    if (dto.name !== undefined) circle.name = dto.name;
    if (dto.description !== undefined) circle.description = dto.description;
    if (dto.visibility !== undefined) circle.visibility = dto.visibility;
    circle.joinMode = CircleJoinMode.OPEN;
    await this.circles.save(circle);
    await this.notifyMembers(circle);
    return (await this.views(userId, [circle]))[0]!;
  }

  async dissolve(userId: string, circleId: string): Promise<void> {
    const circle = await this.requireCircle(circleId);
    await this.requireRole(circle, userId, [ConversationRole.OWNER]);
    const memberIds = await this.memberIds(circle.conversationId);
    const storedPaths = await this.files.storedPathsForConversation(
      circle.conversationId,
    );
    // Deleting the conversation cascades to the circle, members, messages,
    // envelopes, receipts, file rows, join requests, posts, and comments.
    await this.dataSource
      .getRepository(Conversation)
      .delete({ id: circle.conversationId });
    await this.files.removeStoredFiles(storedPaths);
    this.publisher.circleChanged(memberIds, {
      circleId: circle.id,
      conversationId: circle.conversationId,
    });
  }

  // ------------------------------------------------------------- membership

  async join(userId: string, circleId: string): Promise<object> {
    const circle = await this.requireCircle(circleId);
    if (circle.visibility !== CircleVisibility.PUBLIC) {
      throw new NotFoundException('Circle not found');
    }
    if (!(await this.membershipOf(circle, userId))) {
      await this.addMemberLocked(circle, userId, true);
      await this.notifyMembers(circle);
    }
    return {
      status: 'JOINED',
      circle: (await this.views(userId, [circle]))[0]!,
    };
  }

  async leave(userId: string, circleId: string): Promise<void> {
    const circle = await this.requireCircle(circleId);
    const membership = await this.requireRole(circle, userId, [
      ConversationRole.OWNER,
      ConversationRole.ADMIN,
      ConversationRole.MEMBER,
    ]);
    if (membership.role === ConversationRole.OWNER) {
      throw new BadRequestException(
        'The owner cannot leave the circle; dissolve it instead',
      );
    }
    await this.members.delete({ id: membership.id });
    await this.notifyMembers(circle, [userId]);
  }

  async listMembers(userId: string, circleId: string): Promise<object[]> {
    const circle = await this.requireCircle(circleId);
    const viewer = await this.requireMember(circle, userId);
    const rows = await this.members.find({
      where: { conversationId: circle.conversationId },
      order: { joinedAt: 'ASC' },
    });
    const users = await this.userViews(rows.map((row) => row.userId));
    return rows
      .filter((row) => users.has(row.userId))
      .sort(
        (left, right) =>
          ROLE_ORDER[left.role] - ROLE_ORDER[right.role] ||
          left.joinedAt.getTime() - right.joinedAt.getTime(),
      )
      .map((row) => ({
        user: users.get(row.userId)!,
        role: row.role,
        ...(MANAGER_ROLES.includes(viewer.role) || row.userId === userId
          ? { accessLevel: row.circleAccessLevel }
          : {}),
        joinedAt: row.joinedAt,
      }));
  }

  /** Owners and admins can add their own friends directly (works for private circles). */
  async addMember(
    actorId: string,
    circleId: string,
    targetUserId: string,
  ): Promise<void> {
    const circle = await this.requireCircle(circleId);
    await this.requireRole(circle, actorId, MANAGER_ROLES);
    if (actorId === targetUserId) {
      throw new BadRequestException('You are already a member');
    }
    const friendship = await this.friendships.findOneBy({
      pairKey: userPairKey(actorId, targetUserId),
      status: FriendshipStatus.ACCEPTED,
    });
    if (!friendship) {
      throw new ForbiddenException('Only friends can be added to a circle');
    }
    if (await this.membershipOf(circle, targetUserId)) {
      throw new ConflictException('Already a circle member');
    }
    await this.addMemberLocked(circle, targetUserId);
    await this.notifyMembers(circle);
  }

  async removeMember(
    actorId: string,
    circleId: string,
    targetUserId: string,
  ): Promise<void> {
    const circle = await this.requireCircle(circleId);
    const actor = await this.requireRole(circle, actorId, MANAGER_ROLES);
    if (actorId === targetUserId) {
      throw new BadRequestException('Use leave to exit the circle');
    }
    const target = await this.membershipOf(circle, targetUserId);
    if (!target) {
      throw new NotFoundException('Circle member not found');
    }
    if (
      target.role === ConversationRole.OWNER ||
      (actor.role === ConversationRole.ADMIN &&
        target.role === ConversationRole.ADMIN)
    ) {
      throw new ForbiddenException('Insufficient role to remove this member');
    }
    await this.members.delete({ id: target.id });
    await this.notifyMembers(circle, [targetUserId]);
  }

  async setRole(
    actorId: string,
    circleId: string,
    targetUserId: string,
    role: ConversationRole.ADMIN | ConversationRole.MEMBER,
  ): Promise<void> {
    const circle = await this.requireCircle(circleId);
    await this.requireRole(circle, actorId, [ConversationRole.OWNER]);
    if (actorId === targetUserId) {
      throw new BadRequestException('The owner role cannot be changed here');
    }
    const target = await this.membershipOf(circle, targetUserId);
    if (!target) {
      throw new NotFoundException('Circle member not found');
    }
    await this.members.update({ id: target.id }, { role });
    await this.notifyMembers(circle);
  }

  async listRequests(actorId: string, circleId: string): Promise<object[]> {
    const circle = await this.requireCircle(circleId);
    await this.requireRole(circle, actorId, MANAGER_ROLES);
    return [];
  }

  async respond(
    actorId: string,
    circleId: string,
  ): Promise<void> {
    const circle = await this.requireCircle(circleId);
    await this.requireRole(circle, actorId, MANAGER_ROLES);
    throw new ConflictException('Circle join requests are closed; public circles are open');
  }

  async setAccessLevel(actorId: string, circleId: string, targetId: string, level: number): Promise<void> {
    const circle = await this.requireCircle(circleId);
    await this.dataSource.transaction(async (manager) => {
      const members = await manager.getRepository(ConversationMember)
        .createQueryBuilder('member').setLock('pessimistic_write')
        .where('member.conversationId = :conversationId', { conversationId: circle.conversationId })
        .andWhere('member.userId IN (:...users)', { users: [...new Set([actorId, targetId])] })
        .orderBy('member.id', 'ASC').getMany();
      const actor = members.find((member) => member.userId === actorId);
      const target = members.find((member) => member.userId === targetId);
      if (!actor || !MANAGER_ROLES.includes(actor.role)) {
        throw new ForbiddenException('只有圈主和管理员可设置解密等级');
      }
      if (!target) throw new NotFoundException('Circle member not found');
      if (target.role === ConversationRole.OWNER ||
        (actor.role === ConversationRole.ADMIN &&
          (target.role !== ConversationRole.MEMBER ||
            Math.max(target.circleAccessLevel, level) > actor.circleAccessLevel))) {
        throw new ForbiddenException('无权调整该成员的解密等级');
      }
      await manager.update(ConversationMember, { id: target.id }, { circleAccessLevel: level });
    });
    await this.notifyMembers(circle);
  }

  async postDevices(userId: string, circleId: string, level: number): Promise<object[]> {
    const circle = await this.requireCircle(circleId);
    await this.requireMember(circle, userId);
    const members = await this.members.findBy({
      conversationId: circle.conversationId,
      circleAccessLevel: MoreThanOrEqual(level),
    });
    const devices = await this.activeDevices(this.dataSource.manager, members.map((member) => member.userId));
    return devices.map(({ id, userId, encryptionPublicKey, signingPublicKey, name, platform, createdAt }) =>
      ({ id, userId, encryptionPublicKey, signingPublicKey, name, platform, createdAt }));
  }

  async createEncryptedPost(principal: AccessPrincipal, circleId: string, dto: CreateEncryptedCirclePostDto): Promise<object> {
    const recipientUsers = await this.dataSource.transaction(async (manager) => {
      const circle = await manager.getRepository(Circle).createQueryBuilder('circle')
        .setLock('pessimistic_read').where('circle.id = :circleId', { circleId }).getOne();
      if (!circle) throw new NotFoundException('Circle not found');
      const members = await manager.getRepository(ConversationMember).createQueryBuilder('member')
        .setLock('pessimistic_read').where('member.conversationId = :conversationId', {
          conversationId: circle.conversationId,
        }).orderBy('member.id', 'ASC').getMany();
      if (!members.some((member) => member.userId === principal.userId)) {
        throw new ForbiddenException('Circle membership is required');
      }
      if (!await manager.existsBy(Device, { id: principal.deviceId, userId: principal.userId, revokedAt: IsNull() })) {
        throw new ForbiddenException('Sending device is no longer active');
      }
      const users = members.filter((member) => member.circleAccessLevel >= dto.level).map((member) => member.userId);
      const devices = await this.activeDevices(manager, users);
      const wrappedIds = new Set(dto.envelopes.map((envelope) => envelope.recipientDeviceId));
      if (!devices.length || wrappedIds.size !== dto.envelopes.length ||
        devices.length !== wrappedIds.size || !devices.every((device) => wrappedIds.has(device.id))) {
        throw new BadRequestException('Envelopes must cover every active device authorized for this level');
      }
      if (dto.envelopes.some((envelope) => Buffer.from(envelope.wrappedKey, 'base64').length !== 60)) {
        throw new BadRequestException('Encrypted key is invalid');
      }
      await manager.insert(CirclePost, {
        id: dto.id,
        circleId,
        authorUserId: principal.userId,
        accessLevel: dto.level,
        senderDeviceId: principal.deviceId,
        encryptedPayload: dto.encryptedPayload,
        signature: dto.signature,
      });
      await manager.insert(CirclePostEnvelope, dto.envelopes.map((envelope) => ({
        postId: dto.id,
        recipientDeviceId: envelope.recipientDeviceId,
        wrappedKey: envelope.wrappedKey,
      })));
      return devices.map((device) => device.userId);
    });
    this.publisher.circlePostsChanged(recipientUsers, { circleId, postId: dto.id });
    return { id: dto.id };
  }

  // ------------------------------------------------------------------ posts

  async listPosts(
    principal: AccessPrincipal,
    circleId: string,
    query: CirclePostsQueryDto,
  ): Promise<{ items: object[]; nextCursor: string | null }> {
    const circle = await this.requireCircle(circleId);
    const membership = await this.membershipOf(circle, principal.userId);
    if (!membership && circle.visibility === CircleVisibility.PRIVATE) {
      throw new NotFoundException('Circle not found');
    }
    const level = query.level ?? 0;
    const builder = this.posts
      .createQueryBuilder('post')
      .where('post.circleId = :circleId', { circleId });
    if (level > 0) {
      if (!membership || membership.circleAccessLevel < level) {
        throw new ForbiddenException('没有本级消息的阅读权限');
      }
      builder
        .innerJoin(ConversationMember, 'viewer',
          'viewer.id = :memberId AND viewer.circleAccessLevel >= :level AND viewer.joinedAt <= post.createdAt',
          { memberId: membership.id, level })
        .innerJoin(CirclePostEnvelope, 'delivery',
          'delivery.postId = post.id AND delivery.recipientDeviceId = :deviceId',
          { deviceId: principal.deviceId })
        .andWhere('post.accessLevel = :level', { level });
    } else {
      builder.andWhere(`(
        ((post.accessLevel IS NULL OR post.accessLevel = 0) AND EXISTS (
          SELECT 1 FROM conversation_members member
          WHERE member.conversation_id = :conversationId AND member.user_id = :viewerId
        ))
        OR (post.accessLevel = 0 AND EXISTS (
          SELECT 1 FROM circles current_circle
          WHERE current_circle.id = post.circleId AND current_circle.visibility = 'PUBLIC'
        ))
      )`, { conversationId: circle.conversationId, viewerId: principal.userId });
    }
    if (query.cursor) {
      const cursor = decodeCursor(query.cursor);
      builder.andWhere(
        '(post.createdAt < :createdAt OR (post.createdAt = :createdAt AND post.id < :cursorId))',
        { createdAt: cursor.createdAt, cursorId: cursor.id },
      );
    }
    const rows = await builder
      .orderBy('post.createdAt', 'DESC')
      .addOrderBy('post.id', 'DESC')
      .limit(query.limit + 1)
      .getMany();
    const hasMore = rows.length > query.limit;
    const page = hasMore ? rows.slice(0, query.limit) : rows;
    if (page.length === 0) {
      return { items: [], nextCursor: null };
    }
    const [users, counts, envelopes, devices] = await Promise.all([
      this.userViews(page.map((post) => post.authorUserId)),
      level === 0 ? this.commentCounts(page.map((post) => post.id)) : new Map<string, number>(),
      level > 0 ? this.dataSource.manager.findBy(CirclePostEnvelope, {
        postId: In(page.map((post) => post.id)), recipientDeviceId: principal.deviceId,
      }) : [],
      level > 0 ? this.dataSource.manager.findBy(Device, { id: In(page.map((post) => post.senderDeviceId!)) }) : [],
    ]);
    const envelopeByPost = new Map(envelopes.map((envelope) => [envelope.postId, envelope.wrappedKey]));
    const senderById = new Map(devices.map((device) => [device.id, device]));
    return {
      items: page.flatMap((post) => {
        const author = users.get(post.authorUserId);
        if (!author) return [];
        const view = this.postView(post, author, counts.get(post.id) ?? 0);
        if (level === 0) return [view];
        const device = senderById.get(post.senderDeviceId!);
        const wrappedKey = envelopeByPost.get(post.id);
        if (!device || !wrappedKey) return [];
        return [{ ...view, secureMessage: {
          id: post.id,
          clientMessageId: post.id,
          conversationId: `circle-post:${circleId}:${level}`,
          senderUserId: post.authorUserId,
          kind: 'TEXT',
          encryptedPayload: post.encryptedPayload,
          signature: post.signature,
          protocolVersion: 'e2ee-v1',
          createdAt: post.createdAt,
          wrappedKey,
          senderDevice: {
            id: device.id, userId: device.userId, encryptionPublicKey: device.encryptionPublicKey,
            signingPublicKey: device.signingPublicKey, revokedAt: device.revokedAt,
          },
        } }];
      }),
      nextCursor: hasMore ? encodeCursor(page[page.length - 1]!) : null,
    };
  }

  async createPost(
    userId: string,
    circleId: string,
    dto: CreateCirclePostDto,
  ): Promise<object> {
    const circle = await this.requireCircle(circleId);
    await this.requireMember(circle, userId);
    const post = this.posts.create({
      id: randomUUID(),
      circleId,
      authorUserId: userId,
      body: dto.body,
      accessLevel: dto.level === 0 && circle.visibility === CircleVisibility.PUBLIC ? 0 : null,
    });
    await this.posts.insert(post);
    const saved = await this.posts.findOneByOrFail({ id: post.id });
    const users = await this.userViews([userId]);
    this.publisher.circlePostsChanged(
      await this.memberIds(circle.conversationId),
      { circleId, postId: saved.id },
    );
    return this.postView(saved, users.get(userId)!, 0);
  }

  async deletePost(
    userId: string,
    circleId: string,
    postId: string,
  ): Promise<void> {
    const circle = await this.requireCircle(circleId);
    const membership = await this.requireMember(circle, userId);
    const post = await this.posts.findOneBy({ id: postId, circleId });
    if (!post) {
      throw new NotFoundException('Post not found');
    }
    if (post.authorUserId !== userId && !MANAGER_ROLES.includes(membership.role)) {
      throw new ForbiddenException('Only the author or a circle admin can delete this post');
    }
    const recipients = post.accessLevel
      ? (await this.dataSource.manager.getRepository(Device)
          .createQueryBuilder('device')
          .innerJoin(CirclePostEnvelope, 'delivery',
            'delivery.recipientDeviceId = device.id AND delivery.postId = :postId', { postId })
          .innerJoin(ConversationMember, 'member',
            'member.userId = device.userId AND member.conversationId = :conversationId AND member.circleAccessLevel >= :level',
            { conversationId: circle.conversationId, level: post.accessLevel })
          .select('device.userId', 'userId').distinct(true).getRawMany<{ userId: string }>())
          .map((row) => row.userId)
      : await this.memberIds(circle.conversationId);
    await this.posts.delete({ id: post.id });
    this.publisher.circlePostsChanged(recipients, { circleId, postId });
  }

  async listComments(
    userId: string,
    circleId: string,
    postId: string,
    query: CursorPageQueryDto,
  ): Promise<{ items: object[]; nextCursor: string | null }> {
    const circle = await this.requireCircle(circleId);
    const membership = await this.membershipOf(circle, userId);
    const post = await this.requirePlaintextPost(circleId, postId);
    if (!membership && (circle.visibility !== CircleVisibility.PUBLIC || post.accessLevel !== 0)) {
      throw new NotFoundException('Post not found');
    }
    const builder = this.comments
      .createQueryBuilder('comment')
      .where('comment.postId = :postId', { postId });
    if (query.cursor) {
      const cursor = decodeCursor(query.cursor);
      builder.andWhere(
        '(comment.createdAt > :createdAt OR (comment.createdAt = :createdAt AND comment.id > :cursorId))',
        { createdAt: cursor.createdAt, cursorId: cursor.id },
      );
    }
    const rows = await builder
      .orderBy('comment.createdAt', 'ASC')
      .addOrderBy('comment.id', 'ASC')
      .take(query.limit + 1)
      .getMany();
    const hasMore = rows.length > query.limit;
    const page = hasMore ? rows.slice(0, query.limit) : rows;
    const users = await this.userViews(page.map((comment) => comment.authorUserId));
    return {
      items: page
        .filter((comment) => users.has(comment.authorUserId))
        .map((comment) => this.commentView(comment, users.get(comment.authorUserId)!)),
      nextCursor: hasMore ? encodeCursor(page[page.length - 1]!) : null,
    };
  }

  async createComment(
    userId: string,
    circleId: string,
    postId: string,
    dto: CreateCircleCommentDto,
  ): Promise<object> {
    const circle = await this.requireCircle(circleId);
    await this.requireMember(circle, userId);
    await this.requirePlaintextPost(circleId, postId);
    const comment = this.comments.create({
      id: randomUUID(),
      postId,
      authorUserId: userId,
      body: dto.body,
    });
    await this.comments.insert(comment);
    const saved = await this.comments.findOneByOrFail({ id: comment.id });
    const users = await this.userViews([userId]);
    this.publisher.circlePostsChanged(
      await this.memberIds(circle.conversationId),
      { circleId, postId },
    );
    return this.commentView(saved, users.get(userId)!);
  }

  async deleteComment(
    userId: string,
    circleId: string,
    postId: string,
    commentId: string,
  ): Promise<void> {
    const circle = await this.requireCircle(circleId);
    const membership = await this.requireMember(circle, userId);
    await this.requirePlaintextPost(circleId, postId);
    const comment = await this.comments.findOneBy({ id: commentId, postId });
    if (!comment) {
      throw new NotFoundException('Comment not found');
    }
    if (
      comment.authorUserId !== userId &&
      !MANAGER_ROLES.includes(membership.role)
    ) {
      throw new ForbiddenException(
        'Only the author or a circle admin can delete this comment',
      );
    }
    await this.comments.delete({ id: comment.id });
    this.publisher.circlePostsChanged(
      await this.memberIds(circle.conversationId),
      { circleId, postId },
    );
  }

  // ---------------------------------------------------------------- helpers

  private async requireCircle(circleId: string): Promise<Circle> {
    const circle = await this.circles.findOneBy({ id: circleId });
    if (!circle) {
      throw new NotFoundException('Circle not found');
    }
    return circle;
  }

  private async requirePlaintextPost(circleId: string, postId: string): Promise<CirclePost> {
    const post = await this.posts.findOneBy({ id: postId, circleId });
    if (!post || (post.accessLevel ?? 0) > 0) {
      throw new NotFoundException('Post not found');
    }
    return post;
  }

  private activeDevices(manager: EntityManager, users: string[]): Promise<Device[]> {
    if (!users.length) return Promise.resolve([]);
    return manager.findBy(Device, { userId: In(users), revokedAt: IsNull() });
  }

  private membershipOf(
    circle: Circle,
    userId: string,
  ): Promise<ConversationMember | null> {
    return this.members.findOneBy({
      conversationId: circle.conversationId,
      userId,
    });
  }

  private async requireMember(
    circle: Circle,
    userId: string,
  ): Promise<ConversationMember> {
    const membership = await this.membershipOf(circle, userId);
    if (!membership) {
      throw new ForbiddenException('Circle membership is required');
    }
    return membership;
  }

  private async requireRole(
    circle: Circle,
    userId: string,
    roles: readonly ConversationRole[],
  ): Promise<ConversationMember> {
    const membership = await this.requireMember(circle, userId);
    if (!roles.includes(membership.role)) {
      throw new ForbiddenException('Insufficient circle role');
    }
    return membership;
  }

  /** Adds a MEMBER under a row lock on the circle so the cap cannot be raced. */
  private async addMemberLocked(circle: Circle, userId: string, publicJoin = false): Promise<void> {
    try {
      await this.dataSource.transaction(async (manager) => {
        const current = await manager
          .getRepository(Circle)
          .createQueryBuilder('circle')
          .setLock('pessimistic_write')
          .where('circle.id = :id', { id: circle.id })
          .getOneOrFail();
        if (publicJoin && current.visibility !== CircleVisibility.PUBLIC) {
          throw new NotFoundException('Circle not found');
        }
        if (publicJoin && await manager.existsBy(ConversationMember, { conversationId: circle.conversationId, userId })) {
          return;
        }
        const count = await manager.countBy(ConversationMember, {
          conversationId: circle.conversationId,
        });
        if (count >= MAX_CIRCLE_MEMBERS) {
          throw new ConflictException(
            `Circle is full (${MAX_CIRCLE_MEMBERS} members)`,
          );
        }
        await manager.insert(ConversationMember, {
          id: randomUUID(),
          conversationId: circle.conversationId,
          userId,
          role: ConversationRole.MEMBER,
        });
        await manager.update(
          CircleJoinRequest,
          {
            circleId: circle.id,
            userId,
            status: CircleJoinRequestStatus.PENDING,
          },
          { status: CircleJoinRequestStatus.APPROVED, respondedAt: new Date() },
        );
      });
    } catch (error) {
      if (isUniqueViolation(error)) {
        throw new ConflictException('Already a circle member');
      }
      throw error;
    }
  }

  private async memberIds(conversationId: string): Promise<string[]> {
    const rows = await this.members.find({
      select: { userId: true },
      where: { conversationId },
    });
    return rows.map((row) => row.userId);
  }

  private async notifyMembers(
    circle: Circle,
    extraUserIds: readonly string[] = [],
  ): Promise<void> {
    this.publisher.circleChanged(
      [...(await this.memberIds(circle.conversationId)), ...extraUserIds],
      { circleId: circle.id, conversationId: circle.conversationId },
    );
  }

  private async userViews(
    userIds: readonly string[],
  ): Promise<Map<string, PublicUserView>> {
    const unique = [...new Set(userIds)];
    if (unique.length === 0) {
      return new Map();
    }
    const rows = await this.users.findBy({ id: In(unique) });
    return new Map(
      rows.map((user) => [
        user.id,
        {
          id: user.id,
          username: user.username,
          displayName: user.displayName,
          avatarVersion: user.avatarVersion,
        },
      ]),
    );
  }

  private async commentCounts(postIds: readonly string[]): Promise<Map<string, number>> {
    if (postIds.length === 0) {
      return new Map();
    }
    const rows = await this.comments
      .createQueryBuilder('comment')
      .select('comment.postId', 'postId')
      .addSelect('COUNT(comment.id)', 'count')
      .where('comment.postId IN (:...postIds)', { postIds })
      .groupBy('comment.postId')
      .getRawMany<{ postId: string; count: string }>();
    return new Map(rows.map((row) => [row.postId, Number(row.count)]));
  }

  private async views(userId: string, circles: readonly Circle[]): Promise<object[]> {
    if (circles.length === 0) {
      return [];
    }
    const conversationIds = circles.map((circle) => circle.conversationId);
    const [countRows, memberships] = await Promise.all([
      this.members
        .createQueryBuilder('member')
        .select('member.conversationId', 'conversationId')
        .addSelect('COUNT(member.id)', 'count')
        .where('member.conversationId IN (:...conversationIds)', { conversationIds })
        .groupBy('member.conversationId')
        .getRawMany<{ conversationId: string; count: string }>(),
      this.members.findBy({ userId, conversationId: In(conversationIds) }),
    ]);
    const counts = new Map(
      countRows.map((row) => [row.conversationId, Number(row.count)]),
    );
    const membershipByConversation = new Map(
      memberships.map((member) => [member.conversationId, member]),
    );

    return circles.map((circle) => {
      const membership = membershipByConversation.get(circle.conversationId);
      const myRole = membership?.role ?? null;
      return {
        id: circle.id,
        conversationId: myRole ? circle.conversationId : null,
        name: circle.name,
        description: circle.description,
        visibility: circle.visibility,
        joinMode: circle.joinMode,
        ownerUserId: circle.ownerUserId,
        memberCount: counts.get(circle.conversationId) ?? 0,
        maxMembers: MAX_CIRCLE_MEMBERS,
        myRole,
        myAccessLevel: membership?.circleAccessLevel ?? 0,
        joinRequestStatus: null,
        pendingRequestCount: 0,
        createdAt: circle.createdAt,
        updatedAt: circle.updatedAt,
      };
    });
  }

  private postView(post: CirclePost, author: PublicUserView, commentCount: number) {
    return {
      id: post.id,
      circleId: post.circleId,
      author,
      body: post.body,
      accessLevel: post.accessLevel,
      commentCount,
      createdAt: post.createdAt,
    };
  }

  private commentView(comment: CircleComment, author: PublicUserView): object {
    return {
      id: comment.id,
      postId: comment.postId,
      author,
      body: comment.body,
      createdAt: comment.createdAt,
    };
  }
}
