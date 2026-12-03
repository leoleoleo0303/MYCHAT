import { Module } from '@nestjs/common';
import { TypeOrmModule } from '@nestjs/typeorm';
import {
  FriendInvite,
  FriendRemark,
  Friendship,
  User,
} from '../database/entities';
import { RealtimePublisherModule } from '../realtime/realtime-publisher.module';
import { FriendsController } from './friends.controller';
import { FriendsService } from './friends.service';

@Module({
  imports: [
    TypeOrmModule.forFeature([Friendship, FriendRemark, FriendInvite, User]),
    RealtimePublisherModule,
  ],
  controllers: [FriendsController],
  providers: [FriendsService],
  exports: [FriendsService],
})
export class FriendsModule {}
