import {
  BadRequestException, ConflictException, Injectable, NotFoundException,
  PayloadTooLargeException, ServiceUnavailableException, UnauthorizedException,
} from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { JwtService } from '@nestjs/jwt';
import { createReadStream } from 'node:fs';
import { lstat } from 'node:fs/promises';
import { Readable } from 'node:stream';
import { DataSource } from 'typeorm';
import { MAX_SHORT_VIDEO_BYTES, shortVideoDuration } from './short-video-media';
import { discardShortVideoUpload, shortVideoStoragePath } from './short-video-upload';
import type { ShortVideoFeedDto, UploadShortVideoDto } from './short-videos.dto';

const VIDEO_PAGE_SIZE = 12;
const COMMENT_PAGE_SIZE = 30;
const MAX_OFFSET = 10000;
const PLAYBACK_AUDIENCE = 'short-video-playback';

interface VideoMedia {
  id: string;
  size: number;
  path: string | null;
}

@Injectable()
export class ShortVideosService {
  constructor(
    private readonly database: DataSource,
    private readonly jwt: JwtService,
    private readonly config: ConfigService,
  ) {}

  async upload(user: string, input: UploadShortVideoDto, file?: Express.Multer.File) {
    if (!file?.path || file.size <= 0) throw new BadRequestException('请选择视频文件');
    if (file.size > MAX_SHORT_VIDEO_BYTES) {
      throw new PayloadTooLargeException('短视频大小上限为 1 GB');
    }
    const tags = [...new Set(input.tags.split(/[,，、\s]+/u)
      .map(tag => tag.replace(/^#/, '').toLowerCase()).filter(Boolean))];
    if (tags.length > 8 || tags.some(tag => Array.from(tag).length > 24)) {
      throw new BadRequestException('最多填写 8 个标签，每个标签最多 24 个字符');
    }
    const duration = await shortVideoDuration(file.path, file.size);
    const published = await this.database.transaction(async manager => {
      const inserted: { id: string }[] = await manager.query(
        `INSERT INTO short_videos (id, author_id, caption, tags, duration_ms)
         VALUES ($1, $2, $3, $4, $5) ON CONFLICT (id) DO NOTHING RETURNING id`,
        [input.id, user, input.caption, tags, duration],
      );
      if (inserted.length) {
        await manager.query(
          'INSERT INTO short_video_media (video_id, storage_key, size) VALUES ($1, $2, $3)',
          [input.id, file.filename, file.size],
        );
        return true;
      }
      const [existing] = await manager.query(
        'SELECT author_id FROM short_videos WHERE id = $1', [input.id],
      );
      if (existing?.author_id !== user) throw new ConflictException('视频 ID 已被使用');
      return false;
    });
    if (!published) await discardShortVideoUpload(file);
    return { id: input.id };
  }

  async feed(user: string, query: ShortVideoFeedDto) {
    const now = new Date();
    const snapshot = query.snapshot ? new Date(query.snapshot) : now;
    if (!Number.isFinite(snapshot.getTime()) || snapshot > now) {
      throw new BadRequestException('无效的列表时间');
    }
    const terms = [...new Set([
      query.q?.toLowerCase(),
      ...((query.q ?? '') + ' ' + (query.keywords ?? '')).toLowerCase().split(/[,，、\s]+/u),
    ].filter((term): term is string => !!term))].slice(0, 20);
    const rows: Record<string, unknown>[] = await this.database.query(
      `WITH watched AS (
          SELECT video_id, max(milestone) AS strength
          FROM short_video_views
          WHERE user_id = $1 AND created_at < $2::timestamptz
            AND created_at >= $2::timestamptz - interval '30 days'
            AND $3 = 'recommended' AND cardinality($4::text[]) = 0
          GROUP BY video_id
        ), interests AS (
          SELECT tag, sum(watched.strength) AS weight
          FROM watched JOIN short_videos seen ON seen.id = watched.video_id
          CROSS JOIN LATERAL unnest(seen.tags) AS tags(tag)
          GROUP BY tag
        ), candidates AS (
          SELECT v.id, v.author_id, u.display_name, v.caption, v.tags, v.duration_ms, v.created_at,
            matches.hits, w.video_id IS NULL AS unseen,
            (SELECT coalesce(sum(weight), 0) FROM interests WHERE tag = ANY(v.tags)) AS affinity
          FROM short_videos v JOIN users u ON u.id = v.author_id
          LEFT JOIN watched w ON w.video_id = v.id
          CROSS JOIN LATERAL (
            SELECT count(*) AS hits FROM unnest($4::text[]) AS words(term)
            WHERE strpos(lower(v.caption), term) > 0 OR strpos(lower(u.display_name), term) > 0
              OR strpos(lower(u.username), term) > 0 OR EXISTS (
                SELECT 1 FROM unnest(v.tags) AS tags(tag) WHERE strpos(tag, term) > 0
              )
          ) matches
          WHERE v.created_at <= $2
            AND (cardinality($4) = 0 OR matches.hits > 0)
            AND ($3 <> 'saved' OR EXISTS (
              SELECT 1 FROM short_video_reactions r WHERE r.user_id = $1 AND r.video_id = v.id AND r.kind = 'save'
            ))
            AND ($3 <> 'following' OR EXISTS (
              SELECT 1 FROM short_video_follows f WHERE f.user_id = $1 AND f.author_id = v.author_id
            ))
          ORDER BY hits DESC, unseen DESC, affinity DESC, v.created_at DESC, v.id DESC
          LIMIT $6 OFFSET $5
        )
        SELECT v.id, v.author_id AS "authorId", v.display_name AS "authorName",
          v.caption, v.tags, v.duration_ms AS "durationMs",
          EXISTS (SELECT 1 FROM short_video_reactions r WHERE r.video_id = v.id AND r.user_id = $1 AND r.kind = 'like') AS liked,
          EXISTS (SELECT 1 FROM short_video_reactions r WHERE r.video_id = v.id AND r.user_id = $1 AND r.kind = 'save') AS saved,
          EXISTS (SELECT 1 FROM short_video_follows f WHERE f.user_id = $1 AND f.author_id = v.author_id) AS following,
          (SELECT count(*)::int FROM short_video_reactions r WHERE r.video_id = v.id AND r.kind = 'like') AS "likeCount",
          (SELECT count(*)::int FROM short_video_comments c WHERE c.video_id = v.id) AS "commentCount"
        FROM candidates v
        ORDER BY v.hits DESC, v.unseen DESC, v.affinity DESC, v.created_at DESC, v.id DESC`,
      [user, snapshot, query.mode, terms, query.offset, VIDEO_PAGE_SIZE + 1],
    );
    return { ...this.page(rows, query.offset, VIDEO_PAGE_SIZE), snapshot: snapshot.toISOString() };
  }

  async playbackToken(video: string) {
    await this.requireVideo(video);
    const token = await this.jwt.signAsync({}, {
      subject: video, audience: PLAYBACK_AUDIENCE, expiresIn: '15m',
      secret: this.config.getOrThrow<string>('JWT_ACCESS_SECRET'),
      algorithm: 'HS256',
    });
    return { token };
  }

  async mediaInfo(video: string, token?: string): Promise<VideoMedia> {
    try {
      if (!token) throw new Error('Missing playback token');
      await this.jwt.verifyAsync(token, {
        subject: video, audience: PLAYBACK_AUDIENCE, algorithms: ['HS256'],
        secret: this.config.getOrThrow<string>('JWT_ACCESS_SECRET'),
      });
    } catch {
      throw new UnauthorizedException('视频播放授权已失效');
    }
    const [media] = await this.database.query(
      'SELECT size, storage_key FROM short_video_media WHERE video_id = $1', [video],
    );
    if (!media) throw new NotFoundException('视频不存在');
    const path = media.storage_key ? shortVideoStoragePath(this.config, media.storage_key) : null;
    if (path) {
      try {
        const file = await lstat(path);
        if (!file.isFile() || file.size !== media.size) throw new Error('Incorrect video file size');
      } catch {
        throw new ServiceUnavailableException('暂时无法读取视频文件');
      }
    }
    return { id: video, size: media.size, path };
  }

  async media(video: VideoMedia, start: number, length: number): Promise<Readable> {
    if (video.path) {
      return createReadStream(video.path, { start, end: start + length - 1 });
    }
    const [media] = await this.database.query(
      'SELECT substring(bytes FROM $2 FOR $3) AS bytes FROM short_video_media WHERE video_id = $1',
      [video.id, start + 1, length],
    );
    if (!media) throw new NotFoundException('视频不存在');
    return Readable.from([media.bytes]);
  }

  async react(user: string, video: string, kind: 'like' | 'save', enabled: boolean) {
    await this.requireVideo(video);
    await this.database.query(enabled
      ? 'INSERT INTO short_video_reactions (user_id, video_id, kind) VALUES ($1, $2, $3) ON CONFLICT DO NOTHING'
      : 'DELETE FROM short_video_reactions WHERE user_id = $1 AND video_id = $2 AND kind = $3',
    [user, video, kind]);
  }

  async follow(user: string, author: string, enabled: boolean) {
    if (user === author) throw new BadRequestException('不能关注自己');
    const [target] = await this.database.query('SELECT id FROM users WHERE id = $1', [author]);
    if (!target) throw new NotFoundException('用户不存在');
    await this.database.query(enabled
      ? 'INSERT INTO short_video_follows (user_id, author_id) VALUES ($1, $2) ON CONFLICT DO NOTHING'
      : 'DELETE FROM short_video_follows WHERE user_id = $1 AND author_id = $2',
    [user, author]);
  }

  async watch(user: string, video: string, milestone: number) {
    await this.requireVideo(video);
    await this.database.query(
      `INSERT INTO short_video_views (user_id, video_id, milestone)
       VALUES ($1, $2, $3) ON CONFLICT DO NOTHING`,
      [user, video, milestone],
    );
  }

  async comments(video: string, offset: number) {
    await this.requireVideo(video);
    const rows: Record<string, unknown>[] = await this.database.query(
      `SELECT c.id, u.display_name AS "authorName", c.body
       FROM short_video_comments c JOIN users u ON u.id = c.author_id
       WHERE c.video_id = $1 ORDER BY c.created_at, c.id LIMIT $2 OFFSET $3`,
      [video, COMMENT_PAGE_SIZE + 1, offset],
    );
    return this.page(rows, offset, COMMENT_PAGE_SIZE);
  }

  async comment(user: string, video: string, body: string) {
    await this.requireVideo(video);
    const [row] = await this.database.query(
      `INSERT INTO short_video_comments (video_id, author_id, body)
       VALUES ($1, $2, $3) RETURNING id, body,
        (SELECT display_name FROM users WHERE id = $2) AS "authorName"`,
      [video, user, body],
    );
    return row;
  }

  private async requireVideo(id: string) {
    const [video] = await this.database.query('SELECT id FROM short_videos WHERE id = $1', [id]);
    if (!video) throw new NotFoundException('视频不存在');
  }

  private page<T>(rows: T[], offset: number, size: number) {
    const next = offset + size;
    return { items: rows.slice(0, size), nextOffset: rows.length > size && next <= MAX_OFFSET ? next : null };
  }
}
