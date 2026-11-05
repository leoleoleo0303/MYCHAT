import { Module } from '@nestjs/common';
import { TypeOrmModule } from '@nestjs/typeorm';
import {
  Device,
  PushOutbox,
  PushRegistration,
  Session,
} from '../database/entities';
import { FirebaseMessagingService } from './firebase-messaging.service';
import { PushOutboxWorker } from './push-outbox.worker';
import { PushOutboxWriter } from './push-outbox.writer';
import { PushTokenCryptoService } from './push-token-crypto.service';
import { PushController } from './push.controller';
import { PushService } from './push.service';

@Module({
  imports: [
    TypeOrmModule.forFeature([
      PushRegistration,
      PushOutbox,
      Device,
      Session,
    ]),
  ],
  controllers: [PushController],
  providers: [
    PushService,
    PushTokenCryptoService,
    PushOutboxWriter,
    FirebaseMessagingService,
    PushOutboxWorker,
  ],
  exports: [PushOutboxWriter],
})
export class PushModule {}
