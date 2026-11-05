import { Body, Controller, Get, Patch, Post, Query } from '@nestjs/common';
import { CurrentUser, type AccessPrincipal } from '../common/auth-context';
import {
  ListMessagesQueryDto,
  SendMessageDto,
  UpdateMessageReceiptsDto,
} from './messages.dto';
import { MessagesService } from './messages.service';

@Controller('messages')
export class MessagesController {
  constructor(private readonly messagesService: MessagesService) {}

  @Post()
  send(
    @CurrentUser() principal: AccessPrincipal,
    @Body() dto: SendMessageDto,
  ): Promise<object> {
    return this.messagesService.send(principal, dto);
  }

  @Patch('receipts')
  updateReceipts(
    @CurrentUser() principal: AccessPrincipal,
    @Body() dto: UpdateMessageReceiptsDto,
  ): Promise<object> {
    return this.messagesService.updateReceipts(principal, dto);
  }

  @Get('unread')
  unread(@CurrentUser() principal: AccessPrincipal): Promise<object> {
    return this.messagesService.unread(principal.userId);
  }

  @Get()
  list(
    @CurrentUser() principal: AccessPrincipal,
    @Query() query: ListMessagesQueryDto,
  ): Promise<{ items: object[]; nextCursor: string | null }> {
    return this.messagesService.list(principal, query);
  }
}
