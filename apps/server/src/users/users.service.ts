import {
  BadRequestException,
  ForbiddenException,
  Injectable,
  NotFoundException,
} from '@nestjs/common';
import { InjectRepository } from '@nestjs/typeorm';
import { In, IsNull, Repository } from 'typeorm';
import {
  ConversationMember,
  Device,
  Session,
  User,
} from '../database/entities';
import { RealtimePublisher } from '../realtime/realtime-publisher.module';

function publicUser(user: User): {
  id: string;
  username: string;
  displayName: string;
  avatarVersion: number | null;
  createdAt: Date;
} {
  return {
    id: user.id,
    username: user.username,
    displayName: user.displayName,
    avatarVersion: user.avatarVersion,
    createdAt: user.createdAt,
  };
}

@Injectable()
export class UsersService {
  constructor(
    private readonly publisher: RealtimePublisher,
    @InjectRepository(User)
    private readonly users: Repository<User>,
    @InjectRepository(Device)
    private readonly devices: Repository<Device>,
    @InjectRepository(Session)
    private readonly sessions: Repository<Session>,
    @InjectRepository(ConversationMember)
    private readonly members: Repository<ConversationMember>,
  ) {}

  async me(userId: string): Promise<ReturnType<typeof publicUser>> {
    const user = await this.users.findOneBy({ id: userId });
    if (!user) {
      throw new NotFoundException('User not found');
    }
    return publicUser(user);
  }

  async search(
    currentUserId: string,
    query: string,
  ): Promise<Array<ReturnType<typeof publicUser>>> {
    const users = await this.users
      .createQueryBuilder('user')
      .where('user.id != :currentUserId', { currentUserId })
      .andWhere(
        '(strpos(lower(user.username), lower(:query)) > 0 OR strpos(lower(user.displayName), lower(:query)) > 0)',
        { query },
      )
      .orderBy('user.username', 'ASC')
      .take(20)
      .getMany();
    return users.map(publicUser);
  }

  async ownDevices(userId: string, currentDeviceId: string): Promise<object[]> {
    const devices = await this.devices.find({
      where: { userId },
      order: { createdAt: 'DESC' },
    });
    return devices.map((device) => ({
      id: device.id,
      name: device.name,
      platform: device.platform,
      encryptionPublicKey: device.encryptionPublicKey,
      signingPublicKey: device.signingPublicKey,
      lastSeenAt: device.lastSeenAt,
      revokedAt: device.revokedAt,
      createdAt: device.createdAt,
      current: device.id === currentDeviceId,
    }));
  }

  async conversationDevices(
    requestingUserId: string,
    conversationId: string,
  ): Promise<object[]> {
    const membership = await this.members.findOneBy({
      conversationId,
      userId: requestingUserId,
    });
    if (!membership) {
      throw new ForbiddenException('Conversation membership is required');
    }

    const memberships = await this.members.findBy({ conversationId });
    const userIds = memberships.map((member) => member.userId);
    if (userIds.length === 0) {
      return [];
    }
    const devices = await this.devices.find({
      where: { userId: In(userIds), revokedAt: IsNull() },
      order: { createdAt: 'ASC' },
    });
    return devices.map((device) => ({
      id: device.id,
      userId: device.userId,
      name: device.name,
      platform: device.platform,
      encryptionPublicKey: device.encryptionPublicKey,
      signingPublicKey: device.signingPublicKey,
      createdAt: device.createdAt,
    }));
  }

  async revokeDevice(
    userId: string,
    currentDeviceId: string,
    deviceId: string,
  ): Promise<void> {
    if (deviceId === currentDeviceId) {
      throw new BadRequestException('The current device cannot revoke itself');
    }

    const device = await this.devices.findOneBy({ id: deviceId, userId });
    if (!device) {
      throw new NotFoundException('Device not found');
    }
    if (device.revokedAt) {
      this.publisher.disconnectDevice(deviceId);
      return;
    }

    const revokedAt = new Date();
    await this.devices.manager.transaction(async (manager) => {
      await manager.update(Device, { id: deviceId, userId }, { revokedAt });
      await manager.update(
        Session,
        { deviceId, userId, revokedAt: IsNull() },
        { revokedAt },
      );
    });
    this.publisher.disconnectDevice(deviceId);
  }
}
