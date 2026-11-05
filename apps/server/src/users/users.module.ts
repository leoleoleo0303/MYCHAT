import { Module } from '@nestjs/common';
import { TypeOrmModule } from '@nestjs/typeorm';
import {
  ConversationMember,
  Device,
  Session,
  User,
} from '../database/entities';
import { RealtimePublisherModule } from '../realtime/realtime-publisher.module';
import { UsersController } from './users.controller';
import { UsersService } from './users.service';

@Module({
  imports: [
    TypeOrmModule.forFeature([User, Device, Session, ConversationMember]),
    RealtimePublisherModule,
  ],
  controllers: [UsersController],
  providers: [UsersService],
  exports: [UsersService],
})
export class UsersModule {}
