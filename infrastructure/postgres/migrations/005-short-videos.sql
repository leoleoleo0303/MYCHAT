CREATE TABLE IF NOT EXISTS short_videos (
  id uuid PRIMARY KEY,
  author_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  caption varchar(200) NOT NULL,
  tags varchar(24)[] NOT NULL DEFAULT '{}',
  duration_ms integer NOT NULL CHECK (duration_ms BETWEEN 1 AND 180000),
  created_at timestamptz(3) NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX IF NOT EXISTS idx_short_videos_created ON short_videos(created_at, id);

CREATE TABLE IF NOT EXISTS short_video_media (
  video_id uuid PRIMARY KEY REFERENCES short_videos(id) ON DELETE CASCADE,
  bytes bytea NOT NULL CHECK (octet_length(bytes) BETWEEN 1 AND 26214400),
  size integer NOT NULL CHECK (size = octet_length(bytes))
);

CREATE TABLE IF NOT EXISTS short_video_reactions (
  user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  video_id uuid NOT NULL REFERENCES short_videos(id) ON DELETE CASCADE,
  kind varchar(4) NOT NULL CHECK (kind IN ('like', 'save')),
  PRIMARY KEY (user_id, video_id, kind)
);
CREATE INDEX IF NOT EXISTS idx_short_video_reactions_video ON short_video_reactions(video_id, kind);

CREATE TABLE IF NOT EXISTS short_video_follows (
  user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  author_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  CHECK (user_id <> author_id),
  PRIMARY KEY (user_id, author_id)
);

CREATE TABLE IF NOT EXISTS short_video_comments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  video_id uuid NOT NULL REFERENCES short_videos(id) ON DELETE CASCADE,
  author_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  body varchar(500) NOT NULL,
  created_at timestamptz(3) NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX IF NOT EXISTS idx_short_video_comments_video ON short_video_comments(video_id, created_at, id);

CREATE TABLE IF NOT EXISTS short_video_views (
  user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  video_id uuid NOT NULL REFERENCES short_videos(id) ON DELETE CASCADE,
  milestone smallint NOT NULL CHECK (milestone IN (1, 2)),
  created_at timestamptz(3) NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (user_id, video_id, milestone)
);
CREATE INDEX IF NOT EXISTS idx_short_video_views_user_recent ON short_video_views(user_id, created_at);
