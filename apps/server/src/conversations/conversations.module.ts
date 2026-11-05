import { Module } from '@nestjs/common';
import { TypeOrmModule } from '@nestjs/typeorm';
import {
  Circle,
  Conversation,
  ConversationMember,
  Friendship,
  FriendRemark,
  Message,
  MessageReceipt,
  User,
} from '../database/entities';
import { ConversationsController } from './conversations.controller';
import { ConversationsService } from './conversations.service';

@Module({
  imports: [
    TypeOrmModule.forFeature([
      Circle,
      Conversation,
      ConversationMember,
      Friendship,
      FriendRemark,
      Message,
      MessageReceipt,
      User,
    ]),
  ],
  controllers: [ConversationsController],
  providers: [ConversationsService],
  exports: [ConversationsService],
})
export class ConversationsModule {}
