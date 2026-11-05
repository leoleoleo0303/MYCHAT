import {
  Controller,
  Delete,
  Get,
  HttpCode,
  HttpStatus,
  Param,
  ParseUUIDPipe,
  Query,
} from '@nestjs/common';
import { CurrentUser, type AccessPrincipal } from '../common/auth-context';
import { SearchUsersQueryDto } from './users.dto';
import { UsersService } from './users.service';

@Controller('users')
export class UsersController {
  constructor(private readonly usersService: UsersService) {}

  @Get('me')
  me(@CurrentUser() principal: AccessPrincipal): Promise<object> {
    return this.usersService.me(principal.userId);
  }

  @Get('search')
  search(
    @CurrentUser() principal: AccessPrincipal,
    @Query() query: SearchUsersQueryDto,
  ): Promise<object[]> {
    return this.usersService.search(principal.userId, query.q);
  }

  @Get('me/devices')
  ownDevices(@CurrentUser() principal: AccessPrincipal): Promise<object[]> {
    return this.usersService.ownDevices(principal.userId, principal.deviceId);
  }

  @Get('conversations/:conversationId/devices')
  conversationDevices(
    @CurrentUser() principal: AccessPrincipal,
    @Param('conversationId', new ParseUUIDPipe({ version: '4' }))
    conversationId: string,
  ): Promise<object[]> {
    return this.usersService.conversationDevices(
      principal.userId,
      conversationId,
    );
  }

  @Delete('me/devices/:deviceId')
  @HttpCode(HttpStatus.NO_CONTENT)
  async revokeDevice(
    @CurrentUser() principal: AccessPrincipal,
    @Param('deviceId', new ParseUUIDPipe({ version: '4' })) deviceId: string,
  ): Promise<void> {
    await this.usersService.revokeDevice(
      principal.userId,
      principal.deviceId,
      deviceId,
    );
  }
}
