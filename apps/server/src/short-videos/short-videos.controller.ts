import {
  Body, Controller, Get, HttpCode, Param, ParseUUIDPipe, Post, Put, Query, Req, Res,
  StreamableFile, UploadedFile, UseInterceptors,
} from '@nestjs/common';
import { FileInterceptor } from '@nestjs/platform-express';
import type { Request, Response } from 'express';
import { CurrentUser, Public, type AccessPrincipal } from '../common/auth-context';
import { ShortVideoUploadInterceptor } from './short-video-upload';
import {
  ShortVideoCommentDto, ShortVideoFeedDto, ShortVideoPageDto,
  ShortVideoToggleDto, ShortVideoWatchDto, UploadShortVideoDto,
} from './short-videos.dto';
import { ShortVideosService } from './short-videos.service';

const uuid = new ParseUUIDPipe({ version: '4' });

@Controller('short-videos')
export class ShortVideosController {
  constructor(private readonly videos: ShortVideosService) {}

  @Get()
  feed(@CurrentUser() user: AccessPrincipal, @Query() query: ShortVideoFeedDto) {
    return this.videos.feed(user.userId, query);
  }

  @Post()
  @UseInterceptors(ShortVideoUploadInterceptor, FileInterceptor('video'))
  upload(
    @CurrentUser() user: AccessPrincipal,
    @Body() input: UploadShortVideoDto,
    @UploadedFile() video?: Express.Multer.File,
  ) {
    return this.videos.upload(user.userId, input, video);
  }

  @Get(':id/playback')
  playback(@Param('id', uuid) id: string) {
    return this.videos.playbackToken(id);
  }

  @Public()
  @Get(':id/media')
  async media(
    @Param('id', uuid) id: string,
    @Query('token') token: string | undefined,
    @Req() request: Request,
    @Res({ passthrough: true }) response: Response,
  ): Promise<StreamableFile | undefined> {
    const media = await this.videos.mediaInfo(id, token);
    const { size } = media;
    const ranges = request.range(size, { combine: true });
    response.setHeader('Accept-Ranges', 'bytes');
    response.setHeader('Cache-Control', 'private, no-store');
    response.setHeader('Content-Type', 'video/mp4');
    response.setHeader('Cross-Origin-Resource-Policy', 'cross-origin');
    response.setHeader('X-Accel-Buffering', 'no');
    if (ranges === -1) {
      response.status(416).setHeader('Content-Range', `bytes */${size}`);
      return;
    }
    let start = 0;
    let end = size - 1;
    if (Array.isArray(ranges) && ranges.type === 'bytes' && ranges.length === 1) {
      ({ start, end } = ranges[0]!);
      response.status(206).setHeader('Content-Range', `bytes ${start}-${end}/${size}`);
    }
    const length = end - start + 1;
    response.setHeader('Content-Length', String(length));
    if (request.method === 'HEAD') return;
    const stream = await this.videos.media(media, start, length);
    response.once('close', () => stream.destroy());
    return new StreamableFile(stream);
  }

  @Put(':id/like')
  @HttpCode(204)
  like(@CurrentUser() user: AccessPrincipal, @Param('id', uuid) id: string, @Body() input: ShortVideoToggleDto) {
    return this.videos.react(user.userId, id, 'like', input.enabled);
  }

  @Put(':id/save')
  @HttpCode(204)
  save(@CurrentUser() user: AccessPrincipal, @Param('id', uuid) id: string, @Body() input: ShortVideoToggleDto) {
    return this.videos.react(user.userId, id, 'save', input.enabled);
  }

  @Put('authors/:id/follow')
  @HttpCode(204)
  follow(@CurrentUser() user: AccessPrincipal, @Param('id', uuid) id: string, @Body() input: ShortVideoToggleDto) {
    return this.videos.follow(user.userId, id, input.enabled);
  }

  @Put(':id/watch')
  @HttpCode(204)
  watch(@CurrentUser() user: AccessPrincipal, @Param('id', uuid) id: string, @Body() input: ShortVideoWatchDto) {
    return this.videos.watch(user.userId, id, input.milestone);
  }

  @Get(':id/comments')
  comments(@Param('id', uuid) id: string, @Query() query: ShortVideoPageDto) {
    return this.videos.comments(id, query.offset);
  }

  @Post(':id/comments')
  comment(@CurrentUser() user: AccessPrincipal, @Param('id', uuid) id: string, @Body() input: ShortVideoCommentDto) {
    return this.videos.comment(user.userId, id, input.body);
  }
}
