import { Injectable, Module } from '@nestjs/common';
import type { Server } from 'socket.io';

@Injectable()
export class RealtimePublisher {
  private server: Server | undefined;

  attach(server: Server): void {
    this.server = server;
  }

  messageCreated(userIds: readonly string[], message: object): void {
    this.emitToUsers(userIds, 'message:new', message);
  }

  messageReceiptsUpdated(userIds: readonly string[], payload: object): void {
    this.emitToUsers(userIds, 'message:receipts', payload);
  }

  messageRecalled(
    userIds: readonly string[],
    payload: { id: string; conversationId: string; recalledAt: Date },
  ): void {
    this.emitToUsers(userIds, 'message:recalled', payload);
  }

  /** Deleted for everyone (all members) or hidden for one user (own devices). */
  messageRemoved(
    userIds: readonly string[],
    payload: { id: string; conversationId: string; scope: 'me' | 'all' },
  ): void {
    this.emitToUsers(userIds, 'message:removed', payload);
  }

  messageEdited(
    userIds: readonly string[],
    payload: { id: string; conversationId: string; editedAt: Date },
  ): void {
    this.emitToUsers(userIds, 'message:edited', payload);
  }

  conversationCleared(
    userId: string,
    payload: { conversationId: string; clearedAt: Date },
  ): void {
    this.emitToUsers([userId], 'conversation:cleared', payload);
  }

  unreadChanged(userId: string, payload: object): void {
    this.emitToUsers([userId], 'conversation:unread', payload);
  }

  /** Friend requests or friendships changed for these users; clients refetch. */
  friendsChanged(userIds: readonly string[]): void {
    this.emitToUsers(userIds, 'friends:changed', {});
  }

  /** Circle metadata, membership, or join requests changed; clients refetch. */
  circleChanged(
    userIds: readonly string[],
    payload: { circleId: string; conversationId: string | null },
  ): void {
    this.emitToUsers(userIds, 'circle:changed', payload);
  }

  /** A post or comment was created or deleted in a circle feed. */
  circlePostsChanged(
    userIds: readonly string[],
    payload: { circleId: string; postId: string },
  ): void {
    this.emitToUsers(userIds, 'circle:posts', payload);
  }

  disconnectSession(sessionId: string): void {
    this.server?.in(`session:${sessionId}`).disconnectSockets(true);
  }

  disconnectDevice(deviceId: string): void {
    this.server?.in(`device:${deviceId}`).disconnectSockets(true);
  }

  private emitToUsers(
    userIds: readonly string[],
    event: string,
    payload: object,
  ): void {
    if (!this.server) {
      return;
    }
    for (const userId of new Set(userIds)) {
      this.server.to(`user:${userId}`).emit(event, payload);
    }
  }
}

@Module({
  providers: [RealtimePublisher],
  exports: [RealtimePublisher],
})
export class RealtimePublisherModule {}
