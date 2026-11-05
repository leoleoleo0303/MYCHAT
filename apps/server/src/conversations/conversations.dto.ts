import { IsUUID } from 'class-validator';

export class DirectConversationDto {
  @IsUUID('4')
  friendUserId!: string;
}
