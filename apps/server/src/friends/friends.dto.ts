import { Transform, Type } from 'class-transformer';
import {
  IsBoolean,
  IsInt,
  IsOptional,
  IsString,
  IsUUID,
  Length,
  Matches,
  Min,
} from 'class-validator';

export class CreateFriendRequestDto {
  @IsUUID('4')
  addresseeId!: string;
}

export class SetFriendRemarkDto {
  @Transform(({ value }: { value: unknown }) =>
    typeof value === 'string' ? value.trim() : value,
  )
  @IsString()
  @Length(1, 64)
  remark!: string;
}

export class CreateFriendInviteDto {
  @IsOptional()
  @Type(() => Number)
  @IsInt()
  @Min(60)
  expiresInSeconds = 300;

  @IsOptional()
  @IsBoolean()
  singleUse = true;
}

export class RedeemFriendInviteDto {
  @IsString()
  @Matches(/^[A-Za-z0-9_-]{43}$/)
  token!: string;
}
