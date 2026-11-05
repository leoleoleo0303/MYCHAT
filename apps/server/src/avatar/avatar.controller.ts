import {
  BadRequestException,
  Controller,
  Delete,
  Get,
  Headers,
  HttpCode,
  HttpStatus,
  Param,
  ParseUUIDPipe,
  Put,
  Res,
  StreamableFile,
  UploadedFile,
  UseInterceptors,
} from '@nestjs/common';
import { FileInterceptor } from '@nestjs/platform-express';
import type { Response } from 'express';
import { CurrentUser, type AccessPrincipal } from '../common/auth-context';
import { AvatarService } from './avatar.service';

@Controller('users')
export class AvatarController {
  constructor(private readonly avatarService: AvatarService) {}

  @Put('me/avatar')
  @UseInterceptors(FileInterceptor('avatar'))
  upload(
    @CurrentUser() principal: AccessPrincipal,
    @UploadedFile() file?: Express.Multer.File,
  ): Promise<{ avatarVersion: number }> {
    if (!file) {
      throw new BadRequestException('multipart field avatar is required');
    }
    return this.avatarService.upload(principal.userId, file);
  }

  @Get(':userId/avatar')
  async download(
    @Param('userId', new ParseUUIDPipe({ version: '4' })) userId: string,
    @Headers('if-none-match') ifNoneMatch: string | undefined,
    @Res({ passthrough: true }) response: Response,
  ): Promise<StreamableFile | undefined> {
    const download = await this.avatarService.download(userId);
    response.setHeader('Content-Type', download.record.contentType);
    response.setHeader('ETag', download.etag);
    response.setHeader('Cache-Control', 'private, max-age=0, must-revalidate');
    response.setHeader('X-Content-Type-Options', 'nosniff');

    if (this.matchesEtag(ifNoneMatch, download.etag)) {
      response.status(HttpStatus.NOT_MODIFIED);
      return undefined;
    }

    response.setHeader('Content-Length', String(download.record.size));
    return new StreamableFile(this.avatarService.open(download.absolutePath));
  }

  @Delete('me/avatar')
  @HttpCode(HttpStatus.NO_CONTENT)
  async remove(@CurrentUser() principal: AccessPrincipal): Promise<void> {
    await this.avatarService.remove(principal.userId);
  }

  private matchesEtag(value: string | undefined, etag: string): boolean {
    if (!value) {
      return false;
    }
    return value.split(',').some((candidate) => {
      const normalized = candidate.trim().replace(/^W\//, '');
      return normalized === '*' || normalized === etag;
    });
  }
}
