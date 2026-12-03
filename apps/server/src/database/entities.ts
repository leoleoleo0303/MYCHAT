import {
  Check,
  Column,
  CreateDateColumn,
  Entity,
  Index,
  JoinColumn,
  ManyToOne,
  PrimaryColumn,
  PrimaryGeneratedColumn,
  UpdateDateColumn,
} from 'typeorm';

export enum DevicePlatform {
  ANDROID = 'ANDROID',
  IOS = 'IOS',
  WEB = 'WEB',
  DESKTOP = 'DESKTOP',
  OTHER = 'OTHER',
}

export enum FriendshipStatus {
  PENDING = 'PENDING',
  ACCEPTED = 'ACCEPTED',
  REJECTED = 'REJECTED',
}

export enum ConversationType {
  DIRECT = 'DIRECT',
  GROUP = 'GROUP',
}

export enum ConversationRole {
  OWNER = 'OWNER',
  ADMIN = 'ADMIN',
  MEMBER = 'MEMBER',
}

export enum CircleVisibility {
  PUBLIC = 'PUBLIC',
  PRIVATE = 'PRIVATE',
}

export enum CircleJoinMode {
  OPEN = 'OPEN',
  APPROVAL = 'APPROVAL',
}

export enum CircleJoinRequestStatus {
  PENDING = 'PENDING',
  APPROVED = 'APPROVED',
  REJECTED = 'REJECTED',
}

export enum MessageKind {
  TEXT = 'TEXT',
  FILE = 'FILE',
}

export enum PushProvider {
  FCM = 'FCM',
}

export enum PushOutboxKind {
  MESSAGE_NEW = 'MESSAGE_NEW',
}

export enum PushOutboxStatus {
  PENDING = 'PENDING',
  PROCESSING = 'PROCESSING',
  COMPLETED = 'COMPLETED',
  FAILED = 'FAILED',
}

@Entity({ name: 'users' })
export class User {
  @PrimaryGeneratedColumn('uuid')
  id!: string;

  @Index({ unique: true })
  @Column({ type: 'varchar', length: 32 })
  username!: string;

  @Column({ name: 'display_name', type: 'varchar', length: 64 })
  displayName!: string;

  @Column({ name: 'password_hash', type: 'varchar', length: 255, select: false })
  passwordHash!: string;

  @Column({ name: 'avatar_version', type: 'integer', nullable: true })
  avatarVersion!: number | null;

  @CreateDateColumn({ name: 'created_at', type: 'timestamptz' })
  createdAt!: Date;

  @UpdateDateColumn({ name: 'updated_at', type: 'timestamptz' })
  updatedAt!: Date;
}

@Entity({ name: 'user_avatars' })
export class UserAvatar {
  @PrimaryColumn({ name: 'user_id', type: 'uuid' })
  userId!: string;

  @ManyToOne(() => User, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'user_id' })
  user?: User;

  @Index({ unique: true })
  @Column({ name: 'storage_key', type: 'char', length: 64, select: false })
  storageKey!: string;

  @Column({ name: 'content_type', type: 'varchar', length: 64 })
  contentType!: string;

  @Column({ type: 'integer' })
  size!: number;

  @Column({ type: 'char', length: 64 })
  sha256!: string;

  @Column({ type: 'integer' })
  version!: number;

  @CreateDateColumn({ name: 'created_at', type: 'timestamptz' })
  createdAt!: Date;

  @UpdateDateColumn({ name: 'updated_at', type: 'timestamptz' })
  updatedAt!: Date;
}

@Entity({ name: 'devices' })
@Index('UQ_devices_user_encryption_key', ['userId', 'encryptionPublicKey'], {
  unique: true,
})
@Index('UQ_devices_user_signing_key', ['userId', 'signingPublicKey'], {
  unique: true,
})
@Index('IDX_devices_user_active', ['userId', 'revokedAt'])
export class Device {
  @PrimaryGeneratedColumn('uuid')
  id!: string;

  @Column({ name: 'user_id', type: 'uuid' })
  userId!: string;

  @ManyToOne(() => User, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'user_id' })
  user?: User;

  @Column({ type: 'varchar', length: 80 })
  name!: string;

  @Column({ type: 'enum', enum: DevicePlatform })
  platform!: DevicePlatform;

  @Column({ name: 'encryption_public_key', type: 'varchar', length: 64 })
  encryptionPublicKey!: string;

  @Column({ name: 'signing_public_key', type: 'varchar', length: 64 })
  signingPublicKey!: string;

  @Column({ name: 'last_seen_at', type: 'timestamptz', nullable: true })
  lastSeenAt!: Date | null;

  @Column({ name: 'revoked_at', type: 'timestamptz', nullable: true })
  revokedAt!: Date | null;

  @CreateDateColumn({ name: 'created_at', type: 'timestamptz' })
  createdAt!: Date;

  @UpdateDateColumn({ name: 'updated_at', type: 'timestamptz' })
  updatedAt!: Date;
}

@Entity({ name: 'sessions' })
@Index('IDX_sessions_user_device', ['userId', 'deviceId'])
export class Session {
  @PrimaryGeneratedColumn('uuid')
  id!: string;

  @Column({ name: 'user_id', type: 'uuid' })
  userId!: string;

  @ManyToOne(() => User, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'user_id' })
  user?: User;

  @Column({ name: 'device_id', type: 'uuid' })
  deviceId!: string;

  @ManyToOne(() => Device, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'device_id' })
  device?: Device;

  @Index({ unique: true })
  @Column({ name: 'refresh_token_hash', type: 'char', length: 64, select: false })
  refreshTokenHash!: string;

  @Column({ name: 'expires_at', type: 'timestamptz' })
  expiresAt!: Date;

  @Column({ name: 'last_used_at', type: 'timestamptz', nullable: true })
  lastUsedAt!: Date | null;

  @Column({ name: 'revoked_at', type: 'timestamptz', nullable: true })
  revokedAt!: Date | null;

  @CreateDateColumn({ name: 'created_at', type: 'timestamptz' })
  createdAt!: Date;

  @UpdateDateColumn({ name: 'updated_at', type: 'timestamptz' })
  updatedAt!: Date;
}

@Entity({ name: 'friendships' })
@Index('UQ_friendships_pair', ['pairKey'], { unique: true })
@Index('IDX_friendships_addressee_status', ['addresseeId', 'status'])
@Index('IDX_friendships_requester_status', ['requesterId', 'status'])
export class Friendship {
  @PrimaryGeneratedColumn('uuid')
  id!: string;

  @Column({ name: 'pair_key', type: 'varchar', length: 73 })
  pairKey!: string;

  @Column({ name: 'requester_id', type: 'uuid' })
  requesterId!: string;

  @ManyToOne(() => User, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'requester_id' })
  requester?: User;

  @Column({ name: 'addressee_id', type: 'uuid' })
  addresseeId!: string;

  @ManyToOne(() => User, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'addressee_id' })
  addressee?: User;

  @Column({ type: 'enum', enum: FriendshipStatus })
  status!: FriendshipStatus;

  @Column({ name: 'responded_at', type: 'timestamptz', nullable: true })
  respondedAt!: Date | null;

  @CreateDateColumn({ name: 'created_at', type: 'timestamptz' })
  createdAt!: Date;

  @UpdateDateColumn({ name: 'updated_at', type: 'timestamptz' })
  updatedAt!: Date;
}

@Entity({ name: 'friend_remarks' })
@Index('UQ_friend_remarks_owner_friendship', ['friendshipId', 'ownerUserId'], {
  unique: true,
})
@Index('IDX_friend_remarks_owner', ['ownerUserId', 'friendshipId'])
export class FriendRemark {
  @PrimaryGeneratedColumn('uuid')
  id!: string;

  @Column({ name: 'friendship_id', type: 'uuid' })
  friendshipId!: string;

  @ManyToOne(() => Friendship, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'friendship_id' })
  friendship?: Friendship;

  @Column({ name: 'owner_user_id', type: 'uuid' })
  ownerUserId!: string;

  @ManyToOne(() => User, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'owner_user_id' })
  ownerUser?: User;

  @Column({ type: 'varchar', length: 64 })
  remark!: string;

  @CreateDateColumn({ name: 'created_at', type: 'timestamptz' })
  createdAt!: Date;

  @UpdateDateColumn({ name: 'updated_at', type: 'timestamptz' })
  updatedAt!: Date;
}

@Entity({ name: 'friend_invites' })
@Index('IDX_friend_invites_inviter_expiry', ['inviterUserId', 'expiresAt'])
export class FriendInvite {
  @PrimaryGeneratedColumn('uuid')
  id!: string;

  @Column({ name: 'inviter_user_id', type: 'uuid' })
  inviterUserId!: string;

  @ManyToOne(() => User, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'inviter_user_id' })
  inviterUser?: User;

  @Index({ unique: true })
  @Column({ name: 'token_hash', type: 'char', length: 64, select: false })
  tokenHash!: string;

  @Column({ name: 'expires_at', type: 'timestamptz' })
  expiresAt!: Date;

  @Column({ name: 'single_use', type: 'boolean' })
  singleUse!: boolean;

  @Column({ name: 'revoked_at', type: 'timestamptz', nullable: true })
  revokedAt!: Date | null;

  @Column({ name: 'consumed_at', type: 'timestamptz', nullable: true })
  consumedAt!: Date | null;

  @Column({ name: 'consumed_by_user_id', type: 'uuid', nullable: true })
  consumedByUserId!: string | null;

  @ManyToOne(() => User, { onDelete: 'SET NULL', nullable: true })
  @JoinColumn({ name: 'consumed_by_user_id' })
  consumedByUser?: User | null;

  @CreateDateColumn({ name: 'created_at', type: 'timestamptz' })
  createdAt!: Date;

  @UpdateDateColumn({ name: 'updated_at', type: 'timestamptz' })
  updatedAt!: Date;
}

@Entity({ name: 'conversations' })
@Index('UQ_conversations_direct_key', ['directKey'], { unique: true })
export class Conversation {
  @PrimaryGeneratedColumn('uuid')
  id!: string;

  @Column({ type: 'enum', enum: ConversationType, default: ConversationType.DIRECT })
  type!: ConversationType;

  /** Friendship pair key for DIRECT conversations; NULL for GROUP (circles). */
  @Column({ name: 'direct_key', type: 'varchar', length: 73, nullable: true })
  directKey!: string | null;

  @CreateDateColumn({ name: 'created_at', type: 'timestamptz' })
  createdAt!: Date;

  @UpdateDateColumn({ name: 'updated_at', type: 'timestamptz' })
  updatedAt!: Date;
}

@Entity({ name: 'conversation_members' })
@Index('UQ_conversation_members_pair', ['conversationId', 'userId'], {
  unique: true,
})
@Index('IDX_conversation_members_user', ['userId'])
@Check('circle_access_level BETWEEN 0 AND 3')
export class ConversationMember {
  @PrimaryGeneratedColumn('uuid')
  id!: string;

  @Column({ name: 'conversation_id', type: 'uuid' })
  conversationId!: string;

  @ManyToOne(() => Conversation, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'conversation_id' })
  conversation?: Conversation;

  @Column({ name: 'user_id', type: 'uuid' })
  userId!: string;

  @ManyToOne(() => User, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'user_id' })
  user?: User;

  @Column({
    type: 'enum',
    enum: ConversationRole,
    enumName: 'conversation_role_enum',
    default: ConversationRole.MEMBER,
  })
  role!: ConversationRole;

  @Column({ name: 'circle_access_level', type: 'smallint', default: 0 })
  circleAccessLevel!: number;

  @CreateDateColumn({ name: 'joined_at', type: 'timestamptz' })
  joinedAt!: Date;

  /** "Clear chat history" for this member: older messages are hidden from them. */
  @Column({ name: 'cleared_at', type: 'timestamptz', precision: 3, nullable: true })
  clearedAt!: Date | null;
}

@Entity({ name: 'messages' })
@Index('UQ_messages_sender_client_id', ['senderDeviceId', 'clientMessageId'], {
  unique: true,
})
@Index('IDX_messages_conversation_cursor', ['conversationId', 'createdAt', 'id'])
export class Message {
  @PrimaryGeneratedColumn('uuid')
  id!: string;

  @Column({ name: 'client_message_id', type: 'uuid' })
  clientMessageId!: string;

  @Column({ name: 'conversation_id', type: 'uuid' })
  conversationId!: string;

  @ManyToOne(() => Conversation, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'conversation_id' })
  conversation?: Conversation;

  @Column({ name: 'sender_user_id', type: 'uuid' })
  senderUserId!: string;

  @ManyToOne(() => User, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'sender_user_id' })
  senderUser?: User;

  @Column({ name: 'sender_device_id', type: 'uuid' })
  senderDeviceId!: string;

  @ManyToOne(() => Device, { onDelete: 'RESTRICT' })
  @JoinColumn({ name: 'sender_device_id' })
  senderDevice?: Device;

  @Column({ type: 'enum', enum: MessageKind })
  kind!: MessageKind;

  @Column({ name: 'encrypted_payload', type: 'text' })
  encryptedPayload!: string;

  @Column({ type: 'text' })
  signature!: string;

  @Column({ name: 'protocol_version', type: 'varchar', length: 16 })
  protocolVersion!: string;

  @CreateDateColumn({ name: 'created_at', type: 'timestamptz', precision: 3 })
  createdAt!: Date;

  /** Set when the sender recalls the message; ciphertext and envelopes are erased. */
  @Column({ name: 'recalled_at', type: 'timestamptz', precision: 3, nullable: true })
  recalledAt!: Date | null;

  /** Deleted for everyone by the sender; the row stays only as a tombstone. */
  @Column({ name: 'deleted_at', type: 'timestamptz', precision: 3, nullable: true })
  deletedAt!: Date | null;

  /** The sender replaced the ciphertext (text edit). */
  @Column({ name: 'edited_at', type: 'timestamptz', precision: 3, nullable: true })
  editedAt!: Date | null;
}

/** "Delete for me": hides one message from one user on all their devices. */
@Entity({ name: 'message_hides' })
export class MessageHide {
  @PrimaryColumn({ name: 'user_id', type: 'uuid' })
  userId!: string;

  @PrimaryColumn({ name: 'message_id', type: 'uuid' })
  messageId!: string;

  @ManyToOne(() => Message, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'message_id' })
  message?: Message;

  @CreateDateColumn({ name: 'created_at', type: 'timestamptz' })
  createdAt!: Date;
}

@Entity({ name: 'message_envelopes' })
@Index('UQ_message_envelopes_recipient', ['messageId', 'recipientDeviceId'], {
  unique: true,
})
@Index('IDX_message_envelopes_device', ['recipientDeviceId', 'messageId'])
export class MessageEnvelope {
  @PrimaryGeneratedColumn('uuid')
  id!: string;

  @Column({ name: 'message_id', type: 'uuid' })
  messageId!: string;

  @ManyToOne(() => Message, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'message_id' })
  message?: Message;

  @Column({ name: 'recipient_device_id', type: 'uuid' })
  recipientDeviceId!: string;

  @ManyToOne(() => Device, { onDelete: 'RESTRICT' })
  @JoinColumn({ name: 'recipient_device_id' })
  recipientDevice?: Device;

  @Column({ name: 'wrapped_key', type: 'text' })
  wrappedKey!: string;

  @CreateDateColumn({ name: 'created_at', type: 'timestamptz' })
  createdAt!: Date;
}

@Entity({ name: 'message_receipts' })
@Index('UQ_message_receipts_recipient', ['messageId', 'recipientUserId'], {
  unique: true,
})
@Index('IDX_message_receipts_recipient_unread', ['recipientUserId', 'messageId'], {
  where: '"read_at" IS NULL',
})
export class MessageReceipt {
  @PrimaryGeneratedColumn('uuid')
  id!: string;

  @Column({ name: 'message_id', type: 'uuid' })
  messageId!: string;

  @ManyToOne(() => Message, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'message_id' })
  message?: Message;

  @Column({ name: 'recipient_user_id', type: 'uuid' })
  recipientUserId!: string;

  @ManyToOne(() => User, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'recipient_user_id' })
  recipientUser?: User;

  @Column({ name: 'delivered_at', type: 'timestamptz', nullable: true })
  deliveredAt!: Date | null;

  @Column({ name: 'read_at', type: 'timestamptz', nullable: true })
  readAt!: Date | null;

  @CreateDateColumn({ name: 'created_at', type: 'timestamptz' })
  createdAt!: Date;

  @UpdateDateColumn({ name: 'updated_at', type: 'timestamptz' })
  updatedAt!: Date;
}

@Entity({ name: 'encrypted_files' })
@Index('IDX_encrypted_files_conversation', ['conversationId', 'createdAt'])
export class EncryptedFile {
  @PrimaryGeneratedColumn('uuid')
  id!: string;

  @Column({ name: 'conversation_id', type: 'uuid' })
  conversationId!: string;

  @ManyToOne(() => Conversation, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'conversation_id' })
  conversation?: Conversation;

  @Column({ name: 'uploader_user_id', type: 'uuid' })
  uploaderUserId!: string;

  @ManyToOne(() => User, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'uploader_user_id' })
  uploader?: User;

  @Column({ name: 'uploader_device_id', type: 'uuid' })
  uploaderDeviceId!: string;

  @ManyToOne(() => Device, { onDelete: 'RESTRICT' })
  @JoinColumn({ name: 'uploader_device_id' })
  uploaderDevice?: Device;

  @Index({ unique: true })
  @Column({ name: 'storage_key', type: 'char', length: 64, select: false })
  storageKey!: string;

  @Column({ type: 'char', length: 64 })
  sha256!: string;

  @Column({ type: 'integer' })
  size!: number;

  @CreateDateColumn({ name: 'created_at', type: 'timestamptz' })
  createdAt!: Date;
}

@Entity({ name: 'push_registrations' })
@Index('UQ_push_registrations_device_provider', ['deviceId', 'provider'], {
  unique: true,
})
@Index('IDX_push_registrations_user_active', ['userId', 'invalidatedAt'])
export class PushRegistration {
  @PrimaryGeneratedColumn('uuid')
  id!: string;

  @Column({ name: 'user_id', type: 'uuid' })
  userId!: string;

  @ManyToOne(() => User, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'user_id' })
  user?: User;

  @Column({ name: 'device_id', type: 'uuid' })
  deviceId!: string;

  @ManyToOne(() => Device, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'device_id' })
  device?: Device;

  @Column({ name: 'session_id', type: 'uuid' })
  sessionId!: string;

  @ManyToOne(() => Session, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'session_id' })
  session?: Session;

  @Column({ type: 'enum', enum: PushProvider })
  provider!: PushProvider;

  @Index({ unique: true })
  @Column({ name: 'token_hash', type: 'char', length: 64, select: false })
  tokenHash!: string;

  @Column({ name: 'token_ciphertext', type: 'bytea', select: false })
  tokenCiphertext!: Buffer;

  @Column({ name: 'token_iv', type: 'bytea', select: false })
  tokenIv!: Buffer;

  @Column({ name: 'token_tag', type: 'bytea', select: false })
  tokenTag!: Buffer;

  @Column({ name: 'invalidated_at', type: 'timestamptz', nullable: true })
  invalidatedAt!: Date | null;

  @CreateDateColumn({ name: 'created_at', type: 'timestamptz' })
  createdAt!: Date;

  @UpdateDateColumn({ name: 'updated_at', type: 'timestamptz' })
  updatedAt!: Date;
}

@Entity({ name: 'push_outbox' })
@Index(
  'UQ_push_outbox_kind_aggregate_recipient',
  ['kind', 'aggregateId', 'recipientUserId'],
  { unique: true },
)
@Index('IDX_push_outbox_claim', ['status', 'availableAt', 'createdAt'])
@Index('IDX_push_outbox_stale', ['status', 'lockedAt'])
export class PushOutbox {
  @PrimaryGeneratedColumn('uuid')
  id!: string;

  @Column({ type: 'enum', enum: PushOutboxKind })
  kind!: PushOutboxKind;

  @Column({ name: 'aggregate_id', type: 'uuid' })
  aggregateId!: string;

  @Column({ name: 'recipient_user_id', type: 'uuid' })
  recipientUserId!: string;

  @ManyToOne(() => User, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'recipient_user_id' })
  recipientUser?: User;

  @Column({ type: 'jsonb' })
  payload!: Record<string, string>;

  @Column({ type: 'enum', enum: PushOutboxStatus })
  status!: PushOutboxStatus;

  @Column({ type: 'integer', default: 0 })
  attempts!: number;

  @Column({ name: 'available_at', type: 'timestamptz' })
  availableAt!: Date;

  @Column({ name: 'locked_at', type: 'timestamptz', nullable: true })
  lockedAt!: Date | null;

  @Column({ name: 'last_error_code', type: 'varchar', length: 128, nullable: true })
  lastErrorCode!: string | null;

  @CreateDateColumn({ name: 'created_at', type: 'timestamptz' })
  createdAt!: Date;

  @UpdateDateColumn({ name: 'updated_at', type: 'timestamptz' })
  updatedAt!: Date;
}

/**
 * A circle is a GROUP conversation plus discovery metadata. Circle chat stays
 * end-to-end encrypted through the shared messages/envelopes tables; circle
 * posts and comments below are server-readable community content.
 */
@Entity({ name: 'circles' })
@Index('UQ_circles_conversation', ['conversationId'], { unique: true })
@Index('IDX_circles_visibility_created', ['visibility', 'createdAt'])
export class Circle {
  @PrimaryGeneratedColumn('uuid')
  id!: string;

  @Column({ name: 'conversation_id', type: 'uuid' })
  conversationId!: string;

  @ManyToOne(() => Conversation, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'conversation_id' })
  conversation?: Conversation;

  @Column({ type: 'varchar', length: 40 })
  name!: string;

  @Column({ type: 'varchar', length: 300, default: '' })
  description!: string;

  @Column({ type: 'enum', enum: CircleVisibility, enumName: 'circle_visibility_enum' })
  visibility!: CircleVisibility;

  @Column({
    name: 'join_mode',
    type: 'enum',
    enum: CircleJoinMode,
    enumName: 'circle_join_mode_enum',
  })
  joinMode!: CircleJoinMode;

  @Column({ name: 'owner_user_id', type: 'uuid' })
  ownerUserId!: string;

  @ManyToOne(() => User, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'owner_user_id' })
  owner?: User;

  @CreateDateColumn({ name: 'created_at', type: 'timestamptz' })
  createdAt!: Date;

  @UpdateDateColumn({ name: 'updated_at', type: 'timestamptz' })
  updatedAt!: Date;
}

@Entity({ name: 'circle_join_requests' })
@Index('UQ_circle_join_requests_user', ['circleId', 'userId'], { unique: true })
@Index('IDX_circle_join_requests_status', ['circleId', 'status', 'createdAt'])
export class CircleJoinRequest {
  @PrimaryGeneratedColumn('uuid')
  id!: string;

  @Column({ name: 'circle_id', type: 'uuid' })
  circleId!: string;

  @ManyToOne(() => Circle, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'circle_id' })
  circle?: Circle;

  @Column({ name: 'user_id', type: 'uuid' })
  userId!: string;

  @ManyToOne(() => User, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'user_id' })
  user?: User;

  @Column({ type: 'varchar', length: 200, default: '' })
  message!: string;

  @Column({
    type: 'enum',
    enum: CircleJoinRequestStatus,
    enumName: 'circle_join_request_status_enum',
  })
  status!: CircleJoinRequestStatus;

  @Column({ name: 'responder_user_id', type: 'uuid', nullable: true })
  responderUserId!: string | null;

  @ManyToOne(() => User, { onDelete: 'SET NULL' })
  @JoinColumn({ name: 'responder_user_id' })
  responder?: User;

  @Column({ name: 'responded_at', type: 'timestamptz', nullable: true })
  respondedAt!: Date | null;

  @CreateDateColumn({ name: 'created_at', type: 'timestamptz' })
  createdAt!: Date;

  @UpdateDateColumn({ name: 'updated_at', type: 'timestamptz' })
  updatedAt!: Date;
}

@Entity({ name: 'circle_posts' })
@Index('IDX_circle_posts_cursor', ['circleId', 'createdAt', 'id'])
@Index('idx_circle_posts_level_cursor', ['circleId', 'accessLevel', 'createdAt', 'id'])
@Check('access_level BETWEEN 0 AND 3')
@Check('char_length(body) BETWEEN 1 AND 4000')
@Check('circle_posts_content', `(coalesce(access_level, 0) = 0 AND body IS NOT NULL AND sender_device_id IS NULL
  AND encrypted_payload IS NULL AND signature IS NULL)
  OR (coalesce(access_level, 0) BETWEEN 1 AND 3 AND body IS NULL AND sender_device_id IS NOT NULL
  AND encrypted_payload IS NOT NULL AND signature IS NOT NULL)`)
export class CirclePost {
  @PrimaryGeneratedColumn('uuid')
  id!: string;

  @Column({ name: 'circle_id', type: 'uuid' })
  circleId!: string;

  @ManyToOne(() => Circle, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'circle_id' })
  circle?: Circle;

  @Column({ name: 'author_user_id', type: 'uuid' })
  authorUserId!: string;

  @ManyToOne(() => User, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'author_user_id' })
  author?: User;

  @Column({ type: 'text', nullable: true })
  body!: string | null;

  /** Null retains the members-only visibility of old plaintext posts. */
  @Column({ name: 'access_level', type: 'smallint', nullable: true })
  accessLevel!: number | null;

  @Column({ name: 'sender_device_id', type: 'uuid', nullable: true })
  senderDeviceId!: string | null;

  @ManyToOne(() => Device, { onDelete: 'RESTRICT' })
  @JoinColumn({ name: 'sender_device_id' })
  senderDevice?: Device;

  @Column({ name: 'encrypted_payload', type: 'text', nullable: true })
  encryptedPayload!: string | null;

  @Column({ type: 'text', nullable: true })
  signature!: string | null;

  @CreateDateColumn({ name: 'created_at', type: 'timestamptz', precision: 3 })
  createdAt!: Date;
}

@Entity({ name: 'circle_post_envelopes' })
@Index('idx_circle_post_envelopes_device', ['recipientDeviceId', 'postId'])
export class CirclePostEnvelope {
  @PrimaryColumn({ name: 'post_id', type: 'uuid' })
  postId!: string;

  @ManyToOne(() => CirclePost, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'post_id' })
  post?: CirclePost;

  @PrimaryColumn({ name: 'recipient_device_id', type: 'uuid' })
  recipientDeviceId!: string;

  @ManyToOne(() => Device, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'recipient_device_id' })
  recipientDevice?: Device;

  @Column({ name: 'wrapped_key', type: 'text' })
  wrappedKey!: string;
}

@Entity({ name: 'circle_comments' })
@Index('IDX_circle_comments_cursor', ['postId', 'createdAt', 'id'])
export class CircleComment {
  @PrimaryGeneratedColumn('uuid')
  id!: string;

  @Column({ name: 'post_id', type: 'uuid' })
  postId!: string;

  @ManyToOne(() => CirclePost, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'post_id' })
  post?: CirclePost;

  @Column({ name: 'author_user_id', type: 'uuid' })
  authorUserId!: string;

  @ManyToOne(() => User, { onDelete: 'CASCADE' })
  @JoinColumn({ name: 'author_user_id' })
  author?: User;

  @Column({ type: 'varchar', length: 1000 })
  body!: string;

  @CreateDateColumn({ name: 'created_at', type: 'timestamptz', precision: 3 })
  createdAt!: Date;
}
