import { Transform } from 'class-transformer';
import { IsString, Length } from 'class-validator';

export class RegisterFcmTokenDto {
  @Transform(({ value }: { value: unknown }) =>
    typeof value === 'string' ? value.trim() : value,
  )
  @IsString()
  @Length(20, 4096)
  token!: string;
}
