import {
  BadRequestException,
  ConflictException,
  ForbiddenException,
  GoneException,
  Injectable,
  NotFoundException,
} from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { InjectRepository } from '@nestjs/typeorm';
import { createHash, randomBytes, randomUUID } from 'node:crypto';
import { DataSource, EntityManager, In, IsNull, MoreThan, Repository } from 'typeorm';
import { userPairKey } from '../common/pairs';
import {
  FriendInvite,
  FriendRemark,
  Friendship,
  FriendshipStatus,
  User,
} from '../database/entities';
import { RealtimePublisher } from '../realtime/realtime-publisher.module';
import type { CreateFriendInviteDto } from './friends.dto';

interface FriendUserView {
  id: string;
  username: string;
  displayName: string;
  avatarVersion: number | null;
}

interface FriendListItem {
  friendshipId: string;
  user: FriendUserView;
  since: Date | null;
  remark: string | null;
}

interface FriendInviteListItem {
  id: string;
  expiresAt: Date;
  singleUse: boolean;
  revokedAt: Date | null;
  consumedAt: Date | null;
  consumedByUserId: string | null;
  createdAt: Date;
}

function userView(user: User): FriendUserView {
  return {
    id: user.id,
    username: user.username,
    displayName: user.displayName,
    avatarVersion: user.avatarVersion,
  };
}

function requestView(friendship: Friendship): object {
  return {
    id: friendship.id,
    status: friendship.status,
    requester: friendship.requester ? userView(friendship.requester) : undefined,
    addressee: friendship.addressee ? userView(friendship.addressee) : undefined,
    createdAt: friendship.createdAt,
    respondedAt: friendship.respondedAt,
  };
}

function inviteView(invite: FriendInvite): FriendInviteListItem {
  return {
    id: invite.id,
    expiresAt: invite.expiresAt,
    singleUse: invite.singleUse,
    revokedAt: invite.revokedAt,
    consumedAt: invite.consumedAt,
    consumedByUserId: invite.consumedByUserId,
    createdAt: invite.createdAt,
  };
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
export class FriendsService {
  constructor(
    private readonly config: ConfigService,
    private readonly dataSource: DataSource,
    @InjectRepository(Friendship)
    private readonly friendships: Repository<Friendship>,
    @InjectRepository(FriendRemark)
    private readonly remarks: Repository<FriendRemark>,
    @InjectRepository(FriendInvite)
    private readonly invites: Repository<FriendInvite>,
    @InjectRepository(User)
    private readonly users: Repository<User>,
    private readonly publisher: RealtimePublisher,
  ) {}

  async request(requesterId: string, addresseeId: string): Promise<object> {
    if (requesterId === addresseeId) {
      throw new BadRequestException('You cannot add yourself');
    }
    if (!(await this.users.exists({ where: { id: addresseeId } }))) {
      throw new NotFoundException('Addressee not found');
    }

    const pairKey = userPairKey(requesterId, addresseeId);
    try {
      const result = await this.friendships.manager.transaction(
        async (manager) => {
          let friendship = await manager
            .getRepository(Friendship)
            .createQueryBuilder('friendship')
            .where('friendship.pairKey = :pairKey', { pairKey })
            .setLock('pessimistic_write')
            .getOne();

          if (friendship?.status === FriendshipStatus.PENDING) {
            throw new ConflictException('A friend request is already pending');
          }
          if (friendship?.status === FriendshipStatus.ACCEPTED) {
            throw new ConflictException('Users are already friends');
          }

          if (!friendship) {
            friendship = manager.create(Friendship, {
              pairKey,
              requesterId,
              addresseeId,
              status: FriendshipStatus.PENDING,
              respondedAt: null,
            });
          } else {
            friendship.requesterId = requesterId;
            friendship.addresseeId = addresseeId;
            friendship.status = FriendshipStatus.PENDING;
            friendship.respondedAt = null;
          }
          return manager.save(Friendship, friendship);
        },
      );
      result.requester =
        (await this.users.findOneBy({ id: requesterId })) ?? undefined;
      result.addressee =
        (await this.users.findOneBy({ id: addresseeId })) ?? undefined;
      this.publisher.friendsChanged([requesterId, addresseeId]);
      return requestView(result);
    } catch (error) {
      if (isUniqueViolation(error)) {
        throw new ConflictException('A request for this user pair already exists');
      }
      throw error;
    }
  }

  async inbox(userId: string): Promise<object[]> {
    const rows = await this.friendships.find({
      where: { addresseeId: userId, status: FriendshipStatus.PENDING },
      relations: { requester: true, addressee: true },
      order: { createdAt: 'DESC' },
    });
    return rows.map(requestView);
  }

  async outbox(userId: string): Promise<object[]> {
    const rows = await this.friendships.find({
      where: { requesterId: userId, status: FriendshipStatus.PENDING },
      relations: { requester: true, addressee: true },
      order: { createdAt: 'DESC' },
    });
    return rows.map(requestView);
  }

  async respond(
    addresseeId: string,
    requestId: string,
    accept: boolean,
  ): Promise<object> {
    const friendship = await this.friendships.manager.transaction(
      async (manager) => {
        const row = await manager
          .getRepository(Friendship)
          .createQueryBuilder('friendship')
          .where('friendship.id = :requestId', { requestId })
          .setLock('pessimistic_write')
          .getOne();
        if (!row) {
          throw new NotFoundException('Friend request not found');
        }
        if (row.addresseeId !== addresseeId) {
          throw new ForbiddenException('Only the addressee can respond');
        }
        if (row.status !== FriendshipStatus.PENDING) {
          throw new ConflictException('Friend request has already been handled');
        }
        row.status = accept
          ? FriendshipStatus.ACCEPTED
          : FriendshipStatus.REJECTED;
        row.respondedAt = new Date();
        return manager.save(Friendship, row);
      },
    );
    friendship.requester =
      (await this.users.findOneBy({ id: friendship.requesterId })) ?? undefined;
    friendship.addressee =
      (await this.users.findOneBy({ id: friendship.addresseeId })) ?? undefined;
    this.publisher.friendsChanged([friendship.requesterId, friendship.addresseeId]);
    return requestView(friendship);
  }

  async list(userId: string): Promise<FriendListItem[]> {
    const rows = await this.friendships
      .createQueryBuilder('friendship')
      .where('friendship.status = :status', {
        status: FriendshipStatus.ACCEPTED,
      })
      .andWhere(
        '(friendship.requesterId = :userId OR friendship.addresseeId = :userId)',
        { userId },
      )
      .orderBy('friendship.updatedAt', 'DESC')
      .getMany();
    if (rows.length === 0) {
      return [];
    }

    const friendIds = rows.map((row) => this.otherUserId(row, userId));
    const [users, remarks] = await Promise.all([
      this.users.findBy({ id: In(friendIds) }),
      this.remarks.findBy({
        friendshipId: In(rows.map((row) => row.id)),
        ownerUserId: userId,
      }),
    ]);
    const usersById = new Map(users.map((user) => [user.id, user]));
    const remarksByFriendship = new Map(
      remarks.map((remark) => [remark.friendshipId, remark.remark]),
    );

    return rows.flatMap((row) => {
      const friend = usersById.get(this.otherUserId(row, userId));
      return friend
        ? [
            this.friendListItem(
              row,
              friend,
              remarksByFriendship.get(row.id) ?? null,
            ),
          ]
        : [];
    });
  }

  async setRemark(
    ownerUserId: string,
    friendUserId: string,
    remark: string,
  ): Promise<FriendListItem> {
    const friendship = await this.dataSource.transaction(async (manager) => {
      const row = await this.lockAcceptedFriendship(
        manager,
        ownerUserId,
        friendUserId,
      );
      let record = await manager
        .getRepository(FriendRemark)
        .createQueryBuilder('remark')
        .where('remark.friendshipId = :friendshipId', {
          friendshipId: row.id,
        })
        .andWhere('remark.ownerUserId = :ownerUserId', { ownerUserId })
        .setLock('pessimistic_write')
        .getOne();
      if (!record) {
        record = manager.create(FriendRemark, {
          id: randomUUID(),
          friendshipId: row.id,
          ownerUserId,
        });
      }
      record.remark = remark;
      await manager.save(FriendRemark, record);
      return row;
    });
    return this.loadFriendListItem(friendship, ownerUserId, remark);
  }

  async removeRemark(ownerUserId: string, friendUserId: string): Promise<void> {
    await this.dataSource.transaction(async (manager) => {
      const friendship = await this.lockAcceptedFriendship(
        manager,
        ownerUserId,
        friendUserId,
      );
      await manager.delete(FriendRemark, {
        friendshipId: friendship.id,
        ownerUserId,
      });
    });
  }

  async createInvite(
    inviterUserId: string,
    dto: CreateFriendInviteDto,
  ): Promise<{
    id: string;
    token: string;
    qrPayload: string;
    expiresAt: Date;
    singleUse: boolean;
  }> {
    const maximum = this.config.getOrThrow<number>(
      'FRIEND_INVITE_MAX_TTL_SECONDS',
    );
    if (dto.expiresInSeconds > maximum) {
      throw new BadRequestException(
        `expiresInSeconds cannot exceed ${maximum}`,
      );
    }

    const token = randomBytes(32).toString('base64url');
    const expiresAt = new Date(Date.now() + dto.expiresInSeconds * 1000);
    const invite = this.invites.create({
      id: randomUUID(),
      inviterUserId,
      tokenHash: this.hashToken(token),
      expiresAt,
      singleUse: dto.singleUse,
      revokedAt: null,
      consumedAt: null,
      consumedByUserId: null,
    });
    await this.invites.save(invite);
    return {
      id: invite.id,
      token,
      qrPayload: `mywechat://friend-invite?token=${encodeURIComponent(token)}`,
      expiresAt: invite.expiresAt,
      singleUse: invite.singleUse,
    };
  }

  async listInvites(inviterUserId: string): Promise<FriendInviteListItem[]> {
    const rows = await this.invites.find({
      where: {
        inviterUserId,
        expiresAt: MoreThan(new Date()),
      },
      order: { createdAt: 'DESC' },
    });
    return rows.map(inviteView);
  }

  async revokeInvite(inviterUserId: string, inviteId: string): Promise<void> {
    await this.invites.update(
      {
        id: inviteId,
        inviterUserId,
        revokedAt: IsNull(),
        consumedAt: IsNull(),
      },
      { revokedAt: new Date() },
    );
  }

  async redeemInvite(
    redeemerUserId: string,
    token: string,
  ): Promise<FriendListItem> {
    const tokenHash = this.hashToken(token);
    let friendship: Friendship | undefined;
    for (let attempt = 0; attempt < 2; attempt += 1) {
      try {
        friendship = await this.dataSource.transaction((manager) =>
          this.redeemInviteInTransaction(
            manager,
            redeemerUserId,
            tokenHash,
          ),
        );
        break;
      } catch (error) {
        if (attempt === 0 && isUniqueViolation(error)) {
          continue;
        }
        throw error;
      }
    }
    if (!friendship) {
      throw new ConflictException('Could not redeem friend invite');
    }
    this.publisher.friendsChanged([friendship.requesterId, friendship.addresseeId]);
    return this.loadFriendListItem(friendship, redeemerUserId);
  }

  async remove(userId: string, friendUserId: string): Promise<void> {
    if (userId === friendUserId) {
      throw new BadRequestException('Invalid friend');
    }
    const result = await this.friendships.delete({
      pairKey: userPairKey(userId, friendUserId),
      status: FriendshipStatus.ACCEPTED,
    });
    if (!result.affected) {
      throw new NotFoundException('Friendship not found');
    }
    this.publisher.friendsChanged([userId, friendUserId]);
  }

  async areFriends(firstUserId: string, secondUserId: string): Promise<boolean> {
    return this.friendships.exists({
      where: {
        pairKey: userPairKey(firstUserId, secondUserId),
        status: FriendshipStatus.ACCEPTED,
      },
    });
  }

  private async redeemInviteInTransaction(
    manager: EntityManager,
    redeemerUserId: string,
    tokenHash: string,
  ): Promise<Friendship> {
    const invite = await manager
      .getRepository(FriendInvite)
      .createQueryBuilder('invite')
      .addSelect('invite.tokenHash')
      .where('invite.tokenHash = :tokenHash', { tokenHash })
      .setLock('pessimistic_write')
      .getOne();
    if (!invite || invite.revokedAt) {
      throw new GoneException('Friend invite is invalid or unavailable');
    }
    if (invite.inviterUserId === redeemerUserId) {
      throw new BadRequestException('You cannot redeem your own friend invite');
    }

    const pairKey = userPairKey(invite.inviterUserId, redeemerUserId);
    if (invite.singleUse && invite.consumedAt) {
      if (invite.consumedByUserId !== redeemerUserId) {
        throw new GoneException('Friend invite has already been consumed');
      }
      const existing = await manager.getRepository(Friendship).findOneBy({
        pairKey,
        status: FriendshipStatus.ACCEPTED,
      });
      if (!existing) {
        throw new GoneException('Friend invite has already been consumed');
      }
      return existing;
    }
    if (invite.expiresAt.getTime() <= Date.now()) {
      throw new GoneException('Friend invite has expired');
    }

    const pairUserIds = [invite.inviterUserId, redeemerUserId].sort();
    const lockedUsers = await manager
      .getRepository(User)
      .createQueryBuilder('user')
      .where('user.id IN (:...pairUserIds)', { pairUserIds })
      .orderBy('user.id', 'ASC')
      .setLock('pessimistic_write')
      .getMany();
    if (lockedUsers.length !== 2) {
      throw new GoneException('Friend invite is invalid or unavailable');
    }

    let friendship = await manager
      .getRepository(Friendship)
      .createQueryBuilder('friendship')
      .where('friendship.pairKey = :pairKey', { pairKey })
      .setLock('pessimistic_write')
      .getOne();
    const acceptedAt = new Date();
    if (!friendship) {
      friendship = manager.create(Friendship, {
        id: randomUUID(),
        pairKey,
        requesterId: invite.inviterUserId,
        addresseeId: redeemerUserId,
        status: FriendshipStatus.ACCEPTED,
        respondedAt: acceptedAt,
      });
      friendship = await manager.save(Friendship, friendship);
    } else if (friendship.status !== FriendshipStatus.ACCEPTED) {
      friendship.status = FriendshipStatus.ACCEPTED;
      friendship.respondedAt = acceptedAt;
      friendship = await manager.save(Friendship, friendship);
    }

    if (invite.singleUse) {
      invite.consumedAt = acceptedAt;
      invite.consumedByUserId = redeemerUserId;
      await manager.save(FriendInvite, invite);
    }
    return friendship;
  }

  private async lockAcceptedFriendship(
    manager: EntityManager,
    ownerUserId: string,
    friendUserId: string,
  ): Promise<Friendship> {
    if (ownerUserId === friendUserId) {
      throw new BadRequestException('Invalid friend');
    }
    const friendship = await manager
      .getRepository(Friendship)
      .createQueryBuilder('friendship')
      .where('friendship.pairKey = :pairKey', {
        pairKey: userPairKey(ownerUserId, friendUserId),
      })
      .andWhere('friendship.status = :status', {
        status: FriendshipStatus.ACCEPTED,
      })
      .setLock('pessimistic_write')
      .getOne();
    if (!friendship) {
      throw new NotFoundException('Friendship not found');
    }
    return friendship;
  }

  private async loadFriendListItem(
    friendship: Friendship,
    ownerUserId: string,
    knownRemark?: string,
  ): Promise<FriendListItem> {
    const friend = await this.users.findOneBy({
      id: this.otherUserId(friendship, ownerUserId),
    });
    if (!friend) {
      throw new NotFoundException('Friend not found');
    }
    const remark =
      knownRemark ??
      (
        await this.remarks.findOneBy({
          friendshipId: friendship.id,
          ownerUserId,
        })
      )?.remark ??
      null;
    return this.friendListItem(friendship, friend, remark);
  }

  private friendListItem(
    friendship: Friendship,
    friend: User,
    remark: string | null,
  ): FriendListItem {
    return {
      friendshipId: friendship.id,
      user: userView(friend),
      since: friendship.respondedAt,
      remark,
    };
  }

  private otherUserId(friendship: Friendship, currentUserId: string): string {
    return friendship.requesterId === currentUserId
      ? friendship.addresseeId
      : friendship.requesterId;
  }

  private hashToken(token: string): string {
    return createHash('sha256').update(token, 'utf8').digest('hex');
  }
}
