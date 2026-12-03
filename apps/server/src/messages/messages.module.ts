import { Module } from '@nestjs/common';
import { TypeOrmModule } from '@nestjs/typeorm';
import {
  Conversation,
  ConversationMember,
  Device,
  Message,
  MessageEnvelope,
  MessageHide,
  MessageReceipt,
} from '../database/entities';
import { PushModule } from '../push/push.module';
import { RealtimePublisherModule } from '../realtime/realtime-publisher.module';
import { MessagesController } from './messages.controller';
import { MessagesService } from './messages.service';

@Module({
  imports: [
    TypeOrmModule.forFeature([
      Conversation,
      ConversationMember,
      Device,
      Message,
      MessageEnvelope,
      MessageHide,
      MessageReceipt,
    ]),
    PushModule,
    RealtimePublisherModule,
  ],
  controllers: [MessagesController],
  providers: [MessagesService],
  exports: [MessagesService],
})
export class MessagesModule {}
