import {
  Body,
  Controller,
  Delete,
  Get,
  HttpCode,
  Param,
  ParseUUIDPipe,
  Patch,
  Post,
  Put,
  Query,
} from '@nestjs/common';
import { CurrentUser, type AccessPrincipal } from '../common/auth-context';
import {
  ClearConversationDto,
  DeleteMessageQueryDto,
  EditMessageDto,
  ListMessagesQueryDto,
  SendMessageDto,
  UpdateMessageReceiptsDto,
} from './messages.dto';
import { MessagesService, type RecallResult } from './messages.service';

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

  @Post('clear')
  @HttpCode(200)
  clear(
    @CurrentUser() principal: AccessPrincipal,
    @Body() dto: ClearConversationDto,
  ): Promise<object> {
    return this.messagesService.clear(principal, dto.conversationId);
  }

  @Put(':messageId')
  edit(
    @CurrentUser() principal: AccessPrincipal,
    @Param('messageId', new ParseUUIDPipe({ version: '4' })) messageId: string,
    @Body() dto: EditMessageDto,
  ): Promise<object> {
    return this.messagesService.edit(principal, messageId, dto);
  }

  @Delete(':messageId')
  remove(
    @CurrentUser() principal: AccessPrincipal,
    @Param('messageId', new ParseUUIDPipe({ version: '4' })) messageId: string,
    @Query() query: DeleteMessageQueryDto,
  ): Promise<object> {
    return this.messagesService.remove(principal, messageId, query.scope);
  }

  @Post(':messageId/recall')
  @HttpCode(200)
  recall(
    @CurrentUser() principal: AccessPrincipal,
    @Param('messageId', new ParseUUIDPipe({ version: '4' })) messageId: string,
  ): Promise<RecallResult> {
    return this.messagesService.recall(principal, messageId);
  }

  @Get()
  list(
    @CurrentUser() principal: AccessPrincipal,
    @Query() query: ListMessagesQueryDto,
  ): Promise<{ items: object[]; nextCursor: string | null }> {
    return this.messagesService.list(principal, query);
  }
}
