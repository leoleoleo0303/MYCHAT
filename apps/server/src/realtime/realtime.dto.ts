import {
  IsEnum,
  IsInt,
  IsOptional,
  IsString,
  IsUUID,
  Max,
  MaxLength,
  Min,
} from 'class-validator';

export enum CallMediaType {
  AUDIO = 'AUDIO',
  VIDEO = 'VIDEO',
}

export class CallTargetDto {
  @IsUUID('4')
  callId!: string;

  @IsUUID('4')
  conversationId!: string;

  @IsUUID('4')
  targetUserId!: string;
}

export class CallOfferDto extends CallTargetDto {
  @IsString()
  @MaxLength(65_536)
  sdp!: string;

  @IsEnum(CallMediaType)
  mediaType!: CallMediaType;
}

export class CallAnswerDto extends CallTargetDto {
  @IsString()
  @MaxLength(65_536)
  sdp!: string;

  @IsEnum(CallMediaType)
  mediaType!: CallMediaType;
}

export class CallIceDto extends CallTargetDto {
  @IsString()
  @MaxLength(4096)
  candidate!: string;

  @IsOptional()
  @IsString()
  @MaxLength(256)
  sdpMid?: string;

  @IsOptional()
  @IsInt()
  @Min(0)
  @Max(65_535)
  sdpMLineIndex?: number;
}

export class CallEndDto extends CallTargetDto {
  @IsOptional()
  @IsString()
  @MaxLength(256)
  reason?: string;
}
