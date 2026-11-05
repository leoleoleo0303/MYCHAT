import { Body, Controller, Get, Post } from '@nestjs/common';
import { CurrentUser, type AccessPrincipal } from '../common/auth-context';
import { DirectConversationDto } from './conversations.dto';
import { ConversationsService } from './conversations.service';

@Controller('conversations')
export class ConversationsController {
  constructor(private readonly conversationsService: ConversationsService) {}

  @Post('direct')
  direct(
    @CurrentUser() principal: AccessPrincipal,
    @Body() dto: DirectConversationDto,
  ): Promise<object> {
    return this.conversationsService.createOrGet(
      principal.userId,
      dto.friendUserId,
    );
  }

  @Get()
  list(@CurrentUser() principal: AccessPrincipal): Promise<object[]> {
    return this.conversationsService.list(principal.userId);
  }
}
