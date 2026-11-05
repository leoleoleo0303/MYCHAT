import { Module } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { MulterModule } from '@nestjs/platform-express';
import { TypeOrmModule } from '@nestjs/typeorm';
import { memoryStorage } from 'multer';
import { User, UserAvatar } from '../database/entities';
import { AvatarController } from './avatar.controller';
import { AvatarService } from './avatar.service';

@Module({
  imports: [
    TypeOrmModule.forFeature([User, UserAvatar]),
    MulterModule.registerAsync({
      inject: [ConfigService],
      useFactory: (config: ConfigService) => ({
        storage: memoryStorage(),
        limits: {
          fileSize: config.getOrThrow<number>('MAX_AVATAR_BYTES'),
          files: 1,
          fields: 0,
          fieldNameSize: 64,
        },
      }),
    }),
  ],
  controllers: [AvatarController],
  providers: [AvatarService],
})
export class AvatarModule {}
