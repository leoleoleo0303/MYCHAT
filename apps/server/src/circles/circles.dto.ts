import { Transform, Type } from 'class-transformer';
import {
  ArrayMaxSize,
  ArrayMinSize,
  Equals,
  IsArray,
  IsBoolean,
  IsEnum,
  IsIn,
  IsInt,
  IsOptional,
  IsString,
  IsUUID,
  Length,
  Max,
  MaxLength,
  Min,
  ValidateNested,
} from 'class-validator';
import { IsCanonicalBase64 } from '../common/base64.validator';
import {
  CircleJoinMode,
  CircleVisibility,
  ConversationRole,
} from '../database/entities';
import { MessageEnvelopeDto } from '../messages/messages.dto';

const trim = ({ value }: { value: unknown }): unknown =>
  typeof value === 'string' ? value.trim() : value;

export class CreateCircleDto {
  @Transform(trim)
  @IsString()
  @Length(1, 40)
  name!: string;

  @IsOptional()
  @Transform(trim)
  @IsString()
  @MaxLength(300)
  description?: string;

  @IsEnum(CircleVisibility)
  visibility!: CircleVisibility;

  @IsOptional()
  @IsEnum(CircleJoinMode)
  joinMode?: CircleJoinMode;
}

export class UpdateCircleDto {
  @IsOptional()
  @Transform(trim)
  @IsString()
  @Length(1, 40)
  name?: string;

  @IsOptional()
  @Transform(trim)
  @IsString()
  @MaxLength(300)
  description?: string;

  @IsOptional()
  @IsEnum(CircleVisibility)
  visibility?: CircleVisibility;

  @IsOptional()
  @IsEnum(CircleJoinMode)
  joinMode?: CircleJoinMode;
}

export class SearchCirclesQueryDto {
  /** Empty or missing lists the newest public circles. */
  @IsOptional()
  @Transform(trim)
  @IsString()
  @MaxLength(40)
  q?: string;
}

export class JoinCircleDto {
  @IsOptional()
  @Transform(trim)
  @IsString()
  @MaxLength(200)
  message?: string;
}

export class RespondJoinRequestDto {
  @IsBoolean()
  approve!: boolean;
}

export class AddCircleMemberDto {
  @IsUUID('4')
  userId!: string;
}

export class UpdateCircleMemberRoleDto {
  @IsIn([ConversationRole.ADMIN, ConversationRole.MEMBER])
  role!: ConversationRole.ADMIN | ConversationRole.MEMBER;
}

export class CreateCirclePostDto {
  @Transform(trim)
  @IsString()
  @Length(1, 4000)
  body!: string;

  @IsOptional()
  @Equals(0)
  level?: 0;
}

export class CircleAccessLevelDto {
  @IsInt()
  @Min(0)
  @Max(3)
  level!: number;
}

export class CirclePostDevicesQueryDto {
  @Type(() => Number)
  @IsInt()
  @Min(1)
  @Max(3)
  level!: number;
}

export class CreateEncryptedCirclePostDto {
  @IsUUID('4')
  id!: string;

  @IsInt()
  @Min(1)
  @Max(3)
  level!: number;

  @IsCanonicalBase64({ minBytes: 29, maxBytes: 32_768 })
  encryptedPayload!: string;

  @IsCanonicalBase64({ exactBytes: 64 })
  signature!: string;

  @IsArray()
  @ArrayMinSize(1)
  @ArrayMaxSize(2000)
  @ValidateNested({ each: true })
  @Type(() => MessageEnvelopeDto)
  envelopes!: MessageEnvelopeDto[];
}

export class CreateCircleCommentDto {
  @Transform(trim)
  @IsString()
  @Length(1, 1000)
  body!: string;
}

export class CursorPageQueryDto {
  @IsOptional()
  @IsString()
  @MaxLength(256)
  cursor?: string;

  @IsOptional()
  @Type(() => Number)
  @IsInt()
  @Min(1)
  @Max(50)
  limit = 20;
}

export class CirclePostsQueryDto extends CursorPageQueryDto {
  @IsOptional()
  @Type(() => Number)
  @IsInt()
  @Min(0)
  @Max(3)
  level?: number;
}
