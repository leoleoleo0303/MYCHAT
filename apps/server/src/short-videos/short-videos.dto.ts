import { Transform, Type } from 'class-transformer';
import { IsBoolean, IsIn, IsInt, IsISO8601, IsNotEmpty, IsOptional, IsString, IsUUID, Max, MaxLength, Min } from 'class-validator';

const trim = ({ value }: { value: unknown }): unknown =>
  typeof value === 'string' ? value.trim() : value;

export class UploadShortVideoDto {
  @IsUUID('4')
  id!: string;

  @Transform(trim)
  @IsString()
  @IsNotEmpty()
  @MaxLength(200)
  caption!: string;

  @IsString()
  @MaxLength(250)
  tags!: string;
}

export class ShortVideoPageDto {
  @Type(() => Number)
  @IsInt()
  @Min(0)
  @Max(10000)
  offset = 0;
}

export class ShortVideoFeedDto extends ShortVideoPageDto {
  @IsIn(['recommended', 'following', 'saved'])
  mode: 'recommended' | 'following' | 'saved' = 'recommended';

  @IsOptional()
  @Transform(trim)
  @IsString()
  @MaxLength(200)
  q?: string;

  @IsOptional()
  @Transform(trim)
  @IsString()
  @MaxLength(200)
  keywords?: string;

  @IsOptional()
  @IsISO8601({ strict: true, strictSeparator: true })
  snapshot?: string;
}

export class ShortVideoToggleDto {
  @IsBoolean()
  enabled!: boolean;
}

export class ShortVideoCommentDto {
  @Transform(trim)
  @IsString()
  @IsNotEmpty()
  @MaxLength(500)
  body!: string;
}

export class ShortVideoWatchDto {
  @IsInt()
  @IsIn([1, 2])
  milestone!: number;
}
