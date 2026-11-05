import {
  BadRequestException,
  Body,
  Controller,
  Get,
  Param,
  ParseUUIDPipe,
  Post,
  Res,
  StreamableFile,
  UploadedFile,
  UseInterceptors,
} from '@nestjs/common';
import { FileInterceptor } from '@nestjs/platform-express';
import type { Response } from 'express';
import { CurrentUser, type AccessPrincipal } from '../common/auth-context';
import { UploadEncryptedFileDto } from './files.dto';
import { FilesService } from './files.service';

@Controller('files')
export class FilesController {
  constructor(private readonly filesService: FilesService) {}

  @Post()
  @UseInterceptors(FileInterceptor('ciphertext'))
  upload(
    @CurrentUser() principal: AccessPrincipal,
    @Body() dto: UploadEncryptedFileDto,
    @UploadedFile() file?: Express.Multer.File,
  ): Promise<object> {
    if (!file) {
      throw new BadRequestException('multipart field ciphertext is required');
    }
    return this.filesService.upload(
      principal,
      dto.conversationId,
      file,
    );
  }

  @Get(':fileId')
  async download(
    @CurrentUser() principal: AccessPrincipal,
    @Param('fileId', new ParseUUIDPipe({ version: '4' })) fileId: string,
    @Res({ passthrough: true }) response: Response,
  ): Promise<StreamableFile> {
    const download = await this.filesService.download(principal.userId, fileId);
    response.setHeader('Content-Type', 'application/octet-stream');
    response.setHeader('Content-Length', String(download.record.size));
    response.setHeader('Content-Disposition', 'attachment');
    response.setHeader('X-Ciphertext-SHA256', download.record.sha256);
    response.setHeader('X-Content-Type-Options', 'nosniff');
    return new StreamableFile(this.filesService.open(download.absolutePath));
  }
}
