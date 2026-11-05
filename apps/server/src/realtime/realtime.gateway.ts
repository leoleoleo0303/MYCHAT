import {
  HttpException,
  Injectable,
  Logger,
  UnauthorizedException,
  UsePipes,
  ValidationPipe,
} from '@nestjs/common';
import { InjectRepository } from '@nestjs/typeorm';
import {
  ConnectedSocket,
  MessageBody,
  OnGatewayConnection,
  OnGatewayDisconnect,
  OnGatewayInit,
  SubscribeMessage,
  WebSocketGateway,
  WebSocketServer,
  WsException,
} from '@nestjs/websockets';
import type { Server, Socket } from 'socket.io';
import { Repository } from 'typeorm';
import { AuthService } from '../auth/auth.service';
import type { AccessPrincipal } from '../common/auth-context';
import { ConversationsService } from '../conversations/conversations.service';
import { Device } from '../database/entities';
import {
  SendMessageDto,
  UpdateMessageReceiptsDto,
} from '../messages/messages.dto';
import { MessagesService } from '../messages/messages.service';
import {
  CallAnswerDto,
  CallEndDto,
  CallIceDto,
  CallOfferDto,
  CallTargetDto,
} from './realtime.dto';
import { RealtimePublisher } from './realtime-publisher.module';

const socketValidationPipe = new ValidationPipe({
  whitelist: true,
  forbidNonWhitelisted: true,
  transform: true,
});

interface SocketData {
  principal?: AccessPrincipal;
  accessToken?: string;
  expirationTimer?: NodeJS.Timeout;
}

@Injectable()
@UsePipes(socketValidationPipe)
@WebSocketGateway({
  namespace: '/realtime',
  maxHttpBufferSize: 1024 * 1024,
})
export class RealtimeGateway
  implements OnGatewayInit, OnGatewayConnection, OnGatewayDisconnect
{
  private readonly logger = new Logger(RealtimeGateway.name);

  @WebSocketServer()
  private server!: Server;

  constructor(
    private readonly authService: AuthService,
    private readonly messagesService: MessagesService,
    private readonly conversationsService: ConversationsService,
    private readonly publisher: RealtimePublisher,
    @InjectRepository(Device)
    private readonly devices: Repository<Device>,
  ) {}

  afterInit(server: Server): void {
    this.publisher.attach(server);
  }

  async handleConnection(client: Socket): Promise<void> {
    try {
      const value: unknown = (client.handshake.auth as
        | Record<string, unknown>
        | undefined)?.token;
      if (typeof value !== 'string' || !value.startsWith('Bearer ')) {
        throw new UnauthorizedException('Handshake auth.token must be a Bearer token');
      }
      const token = value.slice('Bearer '.length).trim();
      if (!token || token.includes(' ')) {
        throw new UnauthorizedException('Handshake Bearer token is malformed');
      }
      const principal = await this.authService.authenticateAccessToken(token);
      const data = client.data as SocketData;
      data.principal = principal;
      data.accessToken = token;
      await client.join([
        `user:${principal.userId}`,
        `device:${principal.deviceId}`,
        `session:${principal.sessionId}`,
      ]);
      const remaining = principal.accessTokenExpiresAt - Date.now();
      if (remaining <= 0) {
        throw new UnauthorizedException('Access token is expired');
      }
      data.expirationTimer = setTimeout(() => client.disconnect(true), remaining);
    } catch (error) {
      this.logger.warn(`Rejected realtime connection ${client.id}: invalid credentials`);
      client.emit('connect:error', this.errorPayload(error));
      client.disconnect(true);
    }
  }

  async handleDisconnect(client: Socket): Promise<void> {
    const data = client.data as SocketData;
    if (data.expirationTimer) {
      clearTimeout(data.expirationTimer);
    }
    const principal = data.principal;
    if (!principal) {
      return;
    }
    await this.devices
      .update(
        { id: principal.deviceId, userId: principal.userId },
        { lastSeenAt: new Date() },
      )
      .catch(() => undefined);
  }

  @SubscribeMessage('message:send')
  async sendMessage(
    @ConnectedSocket() client: Socket,
    @MessageBody() dto: SendMessageDto,
  ): Promise<object> {
    try {
      const principal = await this.activePrincipal(client);
      return await this.messagesService.send(principal, dto);
    } catch (error) {
      throw this.toWsException(error);
    }
  }

  @SubscribeMessage('message:receipts:update')
  async updateMessageReceipts(
    @ConnectedSocket() client: Socket,
    @MessageBody() dto: UpdateMessageReceiptsDto,
  ): Promise<object> {
    try {
      const principal = await this.activePrincipal(client);
      return await this.messagesService.updateReceipts(principal, dto);
    } catch (error) {
      throw this.toWsException(error);
    }
  }

  @SubscribeMessage('call:offer')
  offer(
    @ConnectedSocket() client: Socket,
    @MessageBody() dto: CallOfferDto,
  ): Promise<{ ok: true }> {
    return this.relay(client, 'call:offer', dto);
  }

  @SubscribeMessage('call:answer')
  answer(
    @ConnectedSocket() client: Socket,
    @MessageBody() dto: CallAnswerDto,
  ): Promise<{ ok: true }> {
    return this.relay(client, 'call:answer', dto);
  }

  @SubscribeMessage('call:ice')
  ice(
    @ConnectedSocket() client: Socket,
    @MessageBody() dto: CallIceDto,
  ): Promise<{ ok: true }> {
    return this.relay(client, 'call:ice', dto);
  }

  @SubscribeMessage('call:end')
  end(
    @ConnectedSocket() client: Socket,
    @MessageBody() dto: CallEndDto,
  ): Promise<{ ok: true }> {
    return this.relay(client, 'call:end', dto);
  }

  private async relay(
    client: Socket,
    event: 'call:offer' | 'call:answer' | 'call:ice' | 'call:end',
    dto: CallTargetDto,
  ): Promise<{ ok: true }> {
    try {
      const principal = await this.activePrincipal(client);
      await this.conversationsService.assertCallParticipants(
        dto.conversationId,
        principal.userId,
        dto.targetUserId,
      );
      this.server.to(`user:${dto.targetUserId}`).emit(event, {
        ...dto,
        callerUserId: principal.userId,
        callerDeviceId: principal.deviceId,
      });
      return { ok: true };
    } catch (error) {
      throw this.toWsException(error);
    }
  }

  private async activePrincipal(client: Socket): Promise<AccessPrincipal> {
    const data = client.data as SocketData;
    if (!data.accessToken) {
      throw new UnauthorizedException('Realtime socket is not authenticated');
    }
    const principal = await this.authService.authenticateAccessToken(
      data.accessToken,
    );
    data.principal = principal;
    return principal;
  }

  private toWsException(error: unknown): WsException {
    if (error instanceof WsException) {
      return error;
    }
    return new WsException(this.errorPayload(error));
  }

  private errorPayload(error: unknown): object {
    if (error instanceof HttpException) {
      const response = error.getResponse();
      return {
        statusCode: error.getStatus(),
        message:
          typeof response === 'string'
            ? response
            : (response as { message?: unknown }).message ?? error.message,
      };
    }
    return { statusCode: 500, message: 'Internal server error' };
  }
}
