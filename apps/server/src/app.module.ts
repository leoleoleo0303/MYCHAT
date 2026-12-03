import { Module } from '@nestjs/common';
import { ConfigModule, ConfigService } from '@nestjs/config';
import { APP_GUARD } from '@nestjs/core';
import { TypeOrmModule } from '@nestjs/typeorm';
import { AccessTokenGuard } from './auth/access-token.guard';
import { AuthModule } from './auth/auth.module';
import { AvatarModule } from './avatar/avatar.module';
import { CirclesModule } from './circles/circles.module';
import { validateEnvironment } from './config/environment';
import { ConversationsModule } from './conversations/conversations.module';
import { FilesModule } from './files/files.module';
import { FriendsModule } from './friends/friends.module';
import { HealthController } from './health.controller';
import { MessagesModule } from './messages/messages.module';
import { PushModule } from './push/push.module';
import { RealtimeModule } from './realtime/realtime.module';
import { ShortVideosModule } from './short-videos/short-videos.module';
import { UsersModule } from './users/users.module';

@Module({
  imports: [
    ConfigModule.forRoot({
      isGlobal: true,
      cache: true,
      validate: validateEnvironment,
    }),
    TypeOrmModule.forRootAsync({
      inject: [ConfigService],
      useFactory: (config: ConfigService) => ({
        type: 'postgres' as const,
        url: config.getOrThrow<string>('DATABASE_URL'),
        autoLoadEntities: true,
        synchronize: config.getOrThrow<boolean>('DB_SYNCHRONIZE'),
      }),
    }),
    AuthModule,
    UsersModule,
    AvatarModule,
    FriendsModule,
    ConversationsModule,
    PushModule,
    MessagesModule,
    FilesModule,
    CirclesModule,
    ShortVideosModule,
    RealtimeModule,
  ],
  controllers: [HealthController],
  providers: [
    {
      provide: APP_GUARD,
      useExisting: AccessTokenGuard,
    },
  ],
})
export class AppModule {}
