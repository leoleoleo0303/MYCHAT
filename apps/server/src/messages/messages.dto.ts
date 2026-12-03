import { Type } from 'class-transformer';
import {
  ArrayMaxSize,
  ArrayMinSize,
  ArrayUnique,
  Equals,
  IsArray,
  IsEnum,
  IsInt,
  IsOptional,
  IsString,
  IsUUID,
  Max,
  MaxLength,
  Min,
  ValidateNested,
} from 'class-validator';
import { IsCanonicalBase64 } from '../common/base64.validator';
import { MessageKind } from '../database/entities';

export enum MessageReceiptUpdateStatus {
  DELIVERED = 'DELIVERED',
  READ = 'READ',
}

export class MessageEnvelopeDto {
  @IsUUID('4')
  recipientDeviceId!: string;

  @IsCanonicalBase64({ minBytes: 1, maxBytes: 256 })
  wrappedKey!: string;
}

export class SendMessageDto {
  @IsUUID('4')
  clientMessageId!: string;

  @IsUUID('4')
  conversationId!: string;

  @IsEnum(MessageKind)
  kind!: MessageKind;

  @IsCanonicalBase64({ minBytes: 1, maxBytes: 131_072 })
  encryptedPayload!: string;

  @IsCanonicalBase64({ exactBytes: 64 })
  signature!: string;

  @Equals('e2ee-v1')
  protocolVersion!: 'e2ee-v1';

  // Circles allow 200 members; this leaves room for several devices each.
  @IsArray()
  @ArrayMinSize(1)
  @ArrayMaxSize(2000)
  @ValidateNested({ each: true })
  @Type(() => MessageEnvelopeDto)
  envelopes!: MessageEnvelopeDto[];
}

/** Replacement ciphertext for an edited TEXT message (same clientMessageId). */
export class EditMessageDto {
  @IsCanonicalBase64({ minBytes: 1, maxBytes: 131_072 })
  encryptedPayload!: string;

  @IsCanonicalBase64({ exactBytes: 64 })
  signature!: string;

  @Equals('e2ee-v1')
  protocolVersion!: 'e2ee-v1';

  @IsArray()
  @ArrayMinSize(1)
  @ArrayMaxSize(2000)
  @ValidateNested({ each: true })
  @Type(() => MessageEnvelopeDto)
  envelopes!: MessageEnvelopeDto[];
}

export enum DeleteScope {
  ME = 'me',
  ALL = 'all',
}

export class DeleteMessageQueryDto {
  @IsEnum(DeleteScope)
  scope!: DeleteScope;
}

export class ClearConversationDto {
  @IsUUID('4')
  conversationId!: string;
}

export class ListMessagesQueryDto {
  @IsUUID('4')
  conversationId!: string;

  @IsOptional()
  @IsString()
  @MaxLength(256)
  cursor?: string;

  @IsOptional()
  @Type(() => Number)
  @IsInt()
  @Min(1)
  @Max(100)
  limit = 50;
}

export class UpdateMessageReceiptsDto {
  @IsUUID('4')
  conversationId!: string;

  @IsArray()
  @ArrayMinSize(1)
  @ArrayMaxSize(100)
  @ArrayUnique()
  @IsUUID('4', { each: true })
  messageIds!: string[];

  @IsEnum(MessageReceiptUpdateStatus)
  status!: MessageReceiptUpdateStatus;
}
