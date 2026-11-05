import { Transform, Type } from 'class-transformer';
import {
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
} from 'class-validator';
import {
  CircleJoinMode,
  CircleVisibility,
  ConversationRole,
} from '../database/entities';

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

  @IsEnum(CircleJoinMode)
  joinMode!: CircleJoinMode;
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
