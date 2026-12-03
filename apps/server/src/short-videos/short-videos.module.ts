import { Module } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { MulterModule } from '@nestjs/platform-express';
import { TypeOrmModule } from '@nestjs/typeorm';
import { shortVideoUploadOptions } from './short-video-upload';
import { ShortVideosController } from './short-videos.controller';
import {
  ShortVideo, ShortVideoComment, ShortVideoFollow, ShortVideoMedia, ShortVideoReaction, ShortVideoView,
} from './short-videos.entities';
import { ShortVideosService } from './short-videos.service';

@Module({
  imports: [
    MulterModule.registerAsync({
      inject: [ConfigService],
      useFactory: shortVideoUploadOptions,
    }),
    TypeOrmModule.forFeature([
      ShortVideo, ShortVideoComment, ShortVideoFollow, ShortVideoMedia, ShortVideoReaction, ShortVideoView,
    ]),
  ],
  controllers: [ShortVideosController],
  providers: [ShortVideosService],
})
export class ShortVideosModule {}
