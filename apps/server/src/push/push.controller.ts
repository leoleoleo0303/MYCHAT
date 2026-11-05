import {
  Body,
  Controller,
  Delete,
  HttpCode,
  HttpStatus,
  Put,
} from '@nestjs/common';
import { CurrentUser, type AccessPrincipal } from '../common/auth-context';
import { RegisterFcmTokenDto } from './push.dto';
import { PushService } from './push.service';

@Controller('push')
export class PushController {
  constructor(private readonly pushService: PushService) {}

  @Put('fcm-token')
  @HttpCode(HttpStatus.NO_CONTENT)
  async registerFcmToken(
    @CurrentUser() principal: AccessPrincipal,
    @Body() dto: RegisterFcmTokenDto,
  ): Promise<void> {
    await this.pushService.registerFcmToken(principal, dto.token);
  }

  @Delete('fcm-token')
  @HttpCode(HttpStatus.NO_CONTENT)
  async removeFcmToken(
    @CurrentUser() principal: AccessPrincipal,
  ): Promise<void> {
    await this.pushService.removeFcmToken(principal);
  }
}
