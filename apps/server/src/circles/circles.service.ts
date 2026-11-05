import {
  BadRequestException,
  ConflictException,
  ForbiddenException,
  Injectable,
  NotFoundException,
} from '@nestjs/common';
import { InjectRepository } from '@nestjs/typeorm';
import { randomUUID } from 'node:crypto';
import { DataSource, In, Repository } from 'typeorm';
import { userPairKey } from '../common/pairs';
import {
  Circle,
  CircleComment,
  CircleJoinMode,
  CircleJoinRequest,
  CircleJoinRequestStatus,
  CirclePost,
  CircleVisibility,
  Conversation,
  ConversationMember,
  ConversationRole,
  ConversationType,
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
  CursorPageQueryDto,
  JoinCircleDto,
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
    @InjectRepository(CircleJoinRequest)
    private readonly requests: Repository<CircleJoinRequest>,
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
      });
      const created = manager.create(Circle, {
        id: randomUUID(),
        conversationId: conversation.id,
        name: dto.name,
        description: dto.description ?? '',
        visibility: dto.visibility,
        joinMode: dto.joinMode,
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
    if (dto.joinMode !== undefined) circle.joinMode = dto.joinMode;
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

  async join(
    userId: string,
    circleId: string,
    dto: JoinCircleDto,
  ): Promise<object> {
    const circle = await this.requireCircle(circleId);
    if (circle.visibility !== CircleVisibility.PUBLIC) {
      throw new NotFoundException('Circle not found');
    }
    if (await this.membershipOf(circle, userId)) {
      throw new ConflictException('Already a circle member');
    }

    if (circle.joinMode === CircleJoinMode.OPEN) {
      await this.addMemberLocked(circle, userId);
      await this.notifyMembers(circle);
      return {
        status: 'JOINED',
        circle: (await this.views(userId, [circle]))[0]!,
      };
    }

    const message = dto.message ?? '';
    const existing = await this.requests.findOneBy({ circleId, userId });
    if (existing) {
      existing.status = CircleJoinRequestStatus.PENDING;
      existing.message = message;
      existing.responderUserId = null;
      existing.respondedAt = null;
      await this.requests.save(existing);
    } else {
      try {
        await this.requests.insert({
          id: randomUUID(),
          circleId,
          userId,
          message,
          status: CircleJoinRequestStatus.PENDING,
          responderUserId: null,
          respondedAt: null,
        });
      } catch (error) {
        if (!isUniqueViolation(error)) {
          throw error;
        }
        // A concurrent request from the same user already exists.
      }
    }
    await this.notifyManagers(circle, [userId]);
    return {
      status: 'PENDING',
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
    await this.requireMember(circle, userId);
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
    target.role = role;
    await this.members.save(target);
    await this.notifyMembers(circle);
  }

  async listRequests(actorId: string, circleId: string): Promise<object[]> {
    const circle = await this.requireCircle(circleId);
    await this.requireRole(circle, actorId, MANAGER_ROLES);
    const rows = await this.requests.find({
      where: { circleId, status: CircleJoinRequestStatus.PENDING },
      order: { createdAt: 'ASC' },
      take: 100,
    });
    const users = await this.userViews(rows.map((row) => row.userId));
    return rows
      .filter((row) => users.has(row.userId))
      .map((row) => ({
        id: row.id,
        user: users.get(row.userId)!,
        message: row.message,
        status: row.status,
        createdAt: row.createdAt,
      }));
  }

  async respond(
    actorId: string,
    circleId: string,
    requestId: string,
    approve: boolean,
  ): Promise<void> {
    const circle = await this.requireCircle(circleId);
    await this.requireRole(circle, actorId, MANAGER_ROLES);
    const request = await this.requests.findOneBy({ id: requestId, circleId });
    if (!request) {
      throw new NotFoundException('Join request not found');
    }
    if (request.status !== CircleJoinRequestStatus.PENDING) {
      throw new ConflictException('Join request was already handled');
    }
    if (approve && !(await this.membershipOf(circle, request.userId))) {
      await this.addMemberLocked(circle, request.userId);
    }
    request.status = approve
      ? CircleJoinRequestStatus.APPROVED
      : CircleJoinRequestStatus.REJECTED;
    request.responderUserId = actorId;
    request.respondedAt = new Date();
    await this.requests.save(request);
    await this.notifyMembers(circle, [request.userId]);
  }

  // ------------------------------------------------------------------ posts

  async listPosts(
    userId: string,
    circleId: string,
    query: CursorPageQueryDto,
  ): Promise<{ items: object[]; nextCursor: string | null }> {
    const circle = await this.requireCircle(circleId);
    await this.requireMember(circle, userId);
    const builder = this.posts
      .createQueryBuilder('post')
      .where('post.circleId = :circleId', { circleId });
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
      .take(query.limit + 1)
      .getMany();
    const hasMore = rows.length > query.limit;
    const page = hasMore ? rows.slice(0, query.limit) : rows;
    if (page.length === 0) {
      return { items: [], nextCursor: null };
    }
    const [users, counts] = await Promise.all([
      this.userViews(page.map((post) => post.authorUserId)),
      this.commentCounts(page.map((post) => post.id)),
    ]);
    return {
      items: page
        .filter((post) => users.has(post.authorUserId))
        .map((post) =>
          this.postView(post, users.get(post.authorUserId)!, counts.get(post.id) ?? 0),
        ),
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
    await this.posts.delete({ id: post.id });
    this.publisher.circlePostsChanged(
      await this.memberIds(circle.conversationId),
      { circleId, postId },
    );
  }

  async listComments(
    userId: string,
    circleId: string,
    postId: string,
    query: CursorPageQueryDto,
  ): Promise<{ items: object[]; nextCursor: string | null }> {
    const circle = await this.requireCircle(circleId);
    await this.requireMember(circle, userId);
    await this.requirePost(circleId, postId);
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
    await this.requirePost(circleId, postId);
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
    await this.requirePost(circleId, postId);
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

  private async requirePost(circleId: string, postId: string): Promise<CirclePost> {
    const post = await this.posts.findOneBy({ id: postId, circleId });
    if (!post) {
      throw new NotFoundException('Post not found');
    }
    return post;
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
  private async addMemberLocked(circle: Circle, userId: string): Promise<void> {
    try {
      await this.dataSource.transaction(async (manager) => {
        await manager
          .getRepository(Circle)
          .createQueryBuilder('circle')
          .setLock('pessimistic_write')
          .where('circle.id = :id', { id: circle.id })
          .getOneOrFail();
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

  private async notifyManagers(
    circle: Circle,
    extraUserIds: readonly string[] = [],
  ): Promise<void> {
    const managers = await this.members.find({
      select: { userId: true },
      where: {
        conversationId: circle.conversationId,
        role: In([...MANAGER_ROLES]),
      },
    });
    this.publisher.circleChanged(
      [...managers.map((row) => row.userId), ...extraUserIds],
      { circleId: circle.id, conversationId: null },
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
    const circleIds = circles.map((circle) => circle.id);
    const [countRows, memberships, requests] = await Promise.all([
      this.members
        .createQueryBuilder('member')
        .select('member.conversationId', 'conversationId')
        .addSelect('COUNT(member.id)', 'count')
        .where('member.conversationId IN (:...conversationIds)', { conversationIds })
        .groupBy('member.conversationId')
        .getRawMany<{ conversationId: string; count: string }>(),
      this.members.findBy({ userId, conversationId: In(conversationIds) }),
      this.requests.findBy({ userId, circleId: In(circleIds) }),
    ]);
    const counts = new Map(
      countRows.map((row) => [row.conversationId, Number(row.count)]),
    );
    const roleByConversation = new Map(
      memberships.map((member) => [member.conversationId, member.role]),
    );
    const requestByCircle = new Map(
      requests.map((request) => [request.circleId, request.status]),
    );

    const managedCircleIds = circles
      .filter((circle) => {
        const role = roleByConversation.get(circle.conversationId);
        return role !== undefined && MANAGER_ROLES.includes(role);
      })
      .map((circle) => circle.id);
    const pendingRows =
      managedCircleIds.length === 0
        ? []
        : await this.requests
            .createQueryBuilder('request')
            .select('request.circleId', 'circleId')
            .addSelect('COUNT(request.id)', 'count')
            .where('request.circleId IN (:...managedCircleIds)', { managedCircleIds })
            .andWhere('request.status = :status', {
              status: CircleJoinRequestStatus.PENDING,
            })
            .groupBy('request.circleId')
            .getRawMany<{ circleId: string; count: string }>();
    const pending = new Map(pendingRows.map((row) => [row.circleId, Number(row.count)]));

    return circles.map((circle) => {
      const myRole = roleByConversation.get(circle.conversationId) ?? null;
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
        joinRequestStatus: myRole ? null : (requestByCircle.get(circle.id) ?? null),
        pendingRequestCount: pending.get(circle.id) ?? 0,
        createdAt: circle.createdAt,
        updatedAt: circle.updatedAt,
      };
    });
  }

  private postView(post: CirclePost, author: PublicUserView, commentCount: number): object {
    return {
      id: post.id,
      circleId: post.circleId,
      author,
      body: post.body,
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
