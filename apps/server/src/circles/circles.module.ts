import { Module } from '@nestjs/common';
import { TypeOrmModule } from '@nestjs/typeorm';
import {
  Circle,
  CircleComment,
  CircleJoinRequest,
  CirclePost,
  CirclePostEnvelope,
  Conversation,
  ConversationMember,
  Friendship,
  User,
} from '../database/entities';
import { FilesModule } from '../files/files.module';
import { RealtimePublisherModule } from '../realtime/realtime-publisher.module';
import { CirclesController } from './circles.controller';
import { CirclesService } from './circles.service';

@Module({
  imports: [
    TypeOrmModule.forFeature([
      Circle,
      CircleComment,
      CircleJoinRequest,
      CirclePost,
      CirclePostEnvelope,
      Conversation,
      ConversationMember,
      Friendship,
      User,
    ]),
    FilesModule,
    RealtimePublisherModule,
  ],
  controllers: [CirclesController],
  providers: [CirclesService],
})
export class CirclesModule {}
