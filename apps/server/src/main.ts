import 'reflect-metadata';
import { Logger, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { NestFactory } from '@nestjs/core';
import { json, urlencoded } from 'express';
import helmet from 'helmet';
import type { Server } from 'node:http';
import { AppModule } from './app.module';
import { ApplicationIoAdapter } from './realtime/redis-io.adapter';

async function bootstrap(): Promise<void> {
  const logger = new Logger('Bootstrap');
  const app = await NestFactory.create(AppModule, { bodyParser: false });
  const config = app.get(ConfigService);
  // Large video uploads can take longer than Node's default five minutes.
  const httpServer: Server = app.getHttpServer();
  httpServer.requestTimeout = 60 * 60 * 1000;

  app.setGlobalPrefix('api');
  app.use(helmet());
  // Circle messages carry one wrapped key per member device (up to 2000).
  app.use(json({ limit: '1mb', strict: true }));
  app.use(
    urlencoded({
      extended: false,
      limit: '32kb',
      parameterLimit: 100,
    }),
  );
  app.useGlobalPipes(
    new ValidationPipe({
      whitelist: true,
      forbidNonWhitelisted: true,
      transform: true,
    }),
  );

  const origins = config
    .getOrThrow<string>('CORS_ORIGINS')
    .split(',')
    .map((origin) => origin.trim())
    .filter(Boolean);
  app.enableCors({ origin: origins, credentials: false });

  const socketAdapter = new ApplicationIoAdapter(app, origins);
  const redisUrl = config.get<string>('REDIS_URL');
  if (redisUrl) {
    try {
      await socketAdapter.connectRedis(redisUrl);
      logger.log('Socket.IO Redis adapter connected');
    } catch (error) {
      const message = error instanceof Error ? error.message : 'unknown error';
      logger.warn(
        `Socket.IO Redis adapter unavailable (${message}); continuing in single-instance mode`,
      );
    }
  }
  app.useWebSocketAdapter(socketAdapter);
  app.enableShutdownHooks();

  const port = config.getOrThrow<number>('PORT');
  // Behind a reverse proxy on a shared host, bind to 127.0.0.1 so the API
  // port is never reachable from the internet directly.
  const host = config.get<string>('HOST')?.trim() || '0.0.0.0';
  await app.listen(port, host);
  logger.log(`MYChat API listening on http://${host}:${port}/api`);
}

void bootstrap();
