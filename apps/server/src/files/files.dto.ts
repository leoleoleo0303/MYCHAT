import { IsUUID } from 'class-validator';

export class UploadEncryptedFileDto {
  @IsUUID('4')
  conversationId!: string;
}
