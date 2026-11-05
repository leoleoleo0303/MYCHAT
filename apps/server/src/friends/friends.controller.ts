import {
  Body,
  Controller,
  Delete,
  Get,
  HttpCode,
  HttpStatus,
  Param,
  ParseUUIDPipe,
  Patch,
  Post,
  Put,
} from '@nestjs/common';
import { CurrentUser, type AccessPrincipal } from '../common/auth-context';
import {
  CreateFriendInviteDto,
  CreateFriendRequestDto,
  RedeemFriendInviteDto,
  SetFriendRemarkDto,
} from './friends.dto';
import { FriendsService } from './friends.service';

@Controller('friends')
export class FriendsController {
  constructor(private readonly friendsService: FriendsService) {}

  @Post('requests')
  request(
    @CurrentUser() principal: AccessPrincipal,
    @Body() dto: CreateFriendRequestDto,
  ): Promise<object> {
    return this.friendsService.request(principal.userId, dto.addresseeId);
  }

  @Get('requests/inbox')
  inbox(@CurrentUser() principal: AccessPrincipal): Promise<object[]> {
    return this.friendsService.inbox(principal.userId);
  }

  @Get('requests/outbox')
  outbox(@CurrentUser() principal: AccessPrincipal): Promise<object[]> {
    return this.friendsService.outbox(principal.userId);
  }

  @Patch('requests/:requestId/accept')
  accept(
    @CurrentUser() principal: AccessPrincipal,
    @Param('requestId', new ParseUUIDPipe({ version: '4' })) requestId: string,
  ): Promise<object> {
    return this.friendsService.respond(principal.userId, requestId, true);
  }

  @Patch('requests/:requestId/reject')
  reject(
    @CurrentUser() principal: AccessPrincipal,
    @Param('requestId', new ParseUUIDPipe({ version: '4' })) requestId: string,
  ): Promise<object> {
    return this.friendsService.respond(principal.userId, requestId, false);
  }

  @Post('invites')
  createInvite(
    @CurrentUser() principal: AccessPrincipal,
    @Body() dto: CreateFriendInviteDto,
  ): Promise<object> {
    return this.friendsService.createInvite(principal.userId, dto);
  }

  @Get('invites')
  listInvites(@CurrentUser() principal: AccessPrincipal): Promise<object[]> {
    return this.friendsService.listInvites(principal.userId);
  }

  @Post('invites/redeem')
  @HttpCode(HttpStatus.OK)
  redeemInvite(
    @CurrentUser() principal: AccessPrincipal,
    @Body() dto: RedeemFriendInviteDto,
  ): Promise<object> {
    return this.friendsService.redeemInvite(principal.userId, dto.token);
  }

  @Delete('invites/:inviteId')
  @HttpCode(HttpStatus.NO_CONTENT)
  async revokeInvite(
    @CurrentUser() principal: AccessPrincipal,
    @Param('inviteId', new ParseUUIDPipe({ version: '4' })) inviteId: string,
  ): Promise<void> {
    await this.friendsService.revokeInvite(principal.userId, inviteId);
  }

  @Get()
  list(@CurrentUser() principal: AccessPrincipal): Promise<object[]> {
    return this.friendsService.list(principal.userId);
  }

  @Put(':friendUserId/remark')
  setRemark(
    @CurrentUser() principal: AccessPrincipal,
    @Param('friendUserId', new ParseUUIDPipe({ version: '4' }))
    friendUserId: string,
    @Body() dto: SetFriendRemarkDto,
  ): Promise<object> {
    return this.friendsService.setRemark(
      principal.userId,
      friendUserId,
      dto.remark,
    );
  }

  @Delete(':friendUserId/remark')
  @HttpCode(HttpStatus.NO_CONTENT)
  async removeRemark(
    @CurrentUser() principal: AccessPrincipal,
    @Param('friendUserId', new ParseUUIDPipe({ version: '4' }))
    friendUserId: string,
  ): Promise<void> {
    await this.friendsService.removeRemark(principal.userId, friendUserId);
  }

  @Delete(':friendUserId')
  @HttpCode(HttpStatus.NO_CONTENT)
  async remove(
    @CurrentUser() principal: AccessPrincipal,
    @Param('friendUserId', new ParseUUIDPipe({ version: '4' }))
    friendUserId: string,
  ): Promise<void> {
    await this.friendsService.remove(principal.userId, friendUserId);
  }
}
