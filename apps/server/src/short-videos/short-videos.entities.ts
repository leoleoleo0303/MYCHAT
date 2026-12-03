import {
  Check, Column, CreateDateColumn, Entity, Index, JoinColumn, ManyToOne,
  OneToOne, PrimaryColumn, PrimaryGeneratedColumn,
} from 'typeorm';
import { User } from '../database/entities';

const cascade = { onDelete: 'CASCADE' } as const;

@Entity('short_videos')
@Check('duration_ms BETWEEN 1 AND 180000')
@Index('idx_short_videos_created', ['createdAt', 'id'])
export class ShortVideo {
  @PrimaryColumn('uuid')
  id!: string;

  @Column('uuid', { name: 'author_id' })
  authorId!: string;

  @ManyToOne(() => User, cascade)
  @JoinColumn({ name: 'author_id' })
  author!: User;

  @Column('varchar', { length: 200 })
  caption!: string;

  @Column('varchar', { array: true, length: 24, default: '{}' })
  tags!: string[];

  @Column('integer', { name: 'duration_ms' })
  durationMs!: number;

  @CreateDateColumn({ name: 'created_at', type: 'timestamptz', precision: 3, default: () => 'clock_timestamp()' })
  createdAt!: Date;
}

@Entity('short_video_media')
@Check('octet_length(bytes) BETWEEN 1 AND 26214400')
@Check('size = octet_length(bytes)')
@Check('short_video_media_source', '(bytes IS NULL) <> (storage_key IS NULL)')
@Check('short_video_media_length', 'size BETWEEN 1 AND 1073741824')
export class ShortVideoMedia {
  @PrimaryColumn('uuid', { name: 'video_id' })
  videoId!: string;

  @OneToOne(() => ShortVideo, cascade)
  @JoinColumn({ name: 'video_id' })
  video!: ShortVideo;

  @Column('bytea', { select: false, nullable: true })
  bytes!: Buffer | null;

  @Column('uuid', { name: 'storage_key', nullable: true, unique: true })
  storageKey!: string | null;

  @Column('integer')
  size!: number;
}

@Entity('short_video_reactions')
@Check("kind IN ('like', 'save')")
@Index('idx_short_video_reactions_video', ['videoId', 'kind'])
export class ShortVideoReaction {
  @PrimaryColumn('uuid', { name: 'user_id' })
  userId!: string;

  @ManyToOne(() => User, cascade)
  @JoinColumn({ name: 'user_id' })
  user!: User;

  @PrimaryColumn('uuid', { name: 'video_id' })
  videoId!: string;

  @ManyToOne(() => ShortVideo, cascade)
  @JoinColumn({ name: 'video_id' })
  video!: ShortVideo;

  @PrimaryColumn('varchar', { length: 4 })
  kind!: 'like' | 'save';
}

@Entity('short_video_follows')
@Check('user_id <> author_id')
export class ShortVideoFollow {
  @PrimaryColumn('uuid', { name: 'user_id' })
  userId!: string;

  @ManyToOne(() => User, cascade)
  @JoinColumn({ name: 'user_id' })
  user!: User;

  @PrimaryColumn('uuid', { name: 'author_id' })
  authorId!: string;

  @ManyToOne(() => User, cascade)
  @JoinColumn({ name: 'author_id' })
  author!: User;
}

@Entity('short_video_comments')
@Index('idx_short_video_comments_video', ['videoId', 'createdAt', 'id'])
export class ShortVideoComment {
  @PrimaryGeneratedColumn('uuid')
  id!: string;

  @Column('uuid', { name: 'video_id' })
  videoId!: string;

  @ManyToOne(() => ShortVideo, cascade)
  @JoinColumn({ name: 'video_id' })
  video!: ShortVideo;

  @Column('uuid', { name: 'author_id' })
  authorId!: string;

  @ManyToOne(() => User, cascade)
  @JoinColumn({ name: 'author_id' })
  author!: User;

  @Column('varchar', { length: 500 })
  body!: string;

  @CreateDateColumn({ name: 'created_at', type: 'timestamptz', precision: 3, default: () => 'clock_timestamp()' })
  createdAt!: Date;
}

@Entity('short_video_views')
@Check('milestone IN (1, 2)')
@Index('idx_short_video_views_user_recent', ['userId', 'createdAt'])
export class ShortVideoView {
  @PrimaryColumn('uuid', { name: 'user_id' })
  userId!: string;

  @ManyToOne(() => User, cascade)
  @JoinColumn({ name: 'user_id' })
  user!: User;

  @PrimaryColumn('uuid', { name: 'video_id' })
  videoId!: string;

  @ManyToOne(() => ShortVideo, cascade)
  @JoinColumn({ name: 'video_id' })
  video!: ShortVideo;

  @PrimaryColumn('smallint')
  milestone!: number;

  @CreateDateColumn({ name: 'created_at', type: 'timestamptz', precision: 3, default: () => 'clock_timestamp()' })
  createdAt!: Date;
}
