import { Module } from '@nestjs/common';
import { TypeOrmModule } from '@nestjs/typeorm';
import { ConversationsModule } from '../conversations/conversations.module';
import { Device } from '../database/entities';
import { MessagesModule } from '../messages/messages.module';
import { RealtimeGateway } from './realtime.gateway';
import { RealtimePublisherModule } from './realtime-publisher.module';

@Module({
  imports: [
    TypeOrmModule.forFeature([Device]),
    ConversationsModule,
    MessagesModule,
    RealtimePublisherModule,
  ],
  providers: [RealtimeGateway],
})
export class RealtimeModule {}
