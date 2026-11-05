import { Logger } from '@nestjs/common';
import type { INestApplicationContext } from '@nestjs/common';
import { IoAdapter } from '@nestjs/platform-socket.io';
import { createAdapter } from '@socket.io/redis-adapter';
import { createClient } from 'redis';
import type { Server, ServerOptions } from 'socket.io';

export class ApplicationIoAdapter extends IoAdapter {
  private readonly redisLogger = new Logger(ApplicationIoAdapter.name);
  private adapterConstructor: ReturnType<typeof createAdapter> | undefined;
  private closeRedisClients: (() => Promise<void>) | undefined;

  constructor(
    app: INestApplicationContext,
    private readonly allowedOrigins: string[],
  ) {
    super(app);
  }

  async connectRedis(url: string): Promise<void> {
    const publisher = createClient({
      url,
      socket: { connectTimeout: 3000, reconnectStrategy: false },
    });
    const subscriber = publisher.duplicate();
    publisher.on('error', (error) =>
      this.redisLogger.warn(`Redis publisher error: ${error.message}`),
    );
    subscriber.on('error', (error) =>
      this.redisLogger.warn(`Redis subscriber error: ${error.message}`),
    );

    try {
      await Promise.all([publisher.connect(), subscriber.connect()]);
    } catch (error) {
      await Promise.allSettled([
        publisher.isOpen ? publisher.quit() : Promise.resolve(),
        subscriber.isOpen ? subscriber.quit() : Promise.resolve(),
      ]);
      throw error;
    }

    this.adapterConstructor = createAdapter(publisher, subscriber);
    this.closeRedisClients = async () => {
      await Promise.allSettled([
        publisher.isOpen ? publisher.quit() : Promise.resolve(),
        subscriber.isOpen ? subscriber.quit() : Promise.resolve(),
      ]);
    };
  }

  override createIOServer(port: number, options?: ServerOptions): Server {
    const server = super.createIOServer(
      port,
      {
        ...options,
        path: options?.path ?? '/socket.io',
        cors: {
          origin: this.allowedOrigins,
          credentials: false,
        },
        // Matches the 1 MB JSON limit: circle messages carry many envelopes.
        maxHttpBufferSize: 1024 * 1024,
      } as ServerOptions,
    );
    if (this.adapterConstructor) {
      server.adapter(this.adapterConstructor);
    }
    return server;
  }

  async closeRedis(): Promise<void> {
    const close = this.closeRedisClients;
    this.closeRedisClients = undefined;
    await close?.();
  }
}
