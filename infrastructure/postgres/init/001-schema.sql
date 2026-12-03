-- Fresh-install schema. PostgreSQL executes this only when its data directory is empty.
CREATE EXTENSION IF NOT EXISTS pgcrypto;

CREATE TYPE device_platform_enum AS ENUM ('ANDROID', 'IOS', 'WEB', 'DESKTOP', 'OTHER');
CREATE TYPE friendship_status_enum AS ENUM ('PENDING', 'ACCEPTED', 'REJECTED');
CREATE TYPE conversation_type_enum AS ENUM ('DIRECT', 'GROUP');
CREATE TYPE conversation_role_enum AS ENUM ('OWNER', 'ADMIN', 'MEMBER');
CREATE TYPE circle_visibility_enum AS ENUM ('PUBLIC', 'PRIVATE');
CREATE TYPE circle_join_mode_enum AS ENUM ('OPEN', 'APPROVAL');
CREATE TYPE circle_join_request_status_enum AS ENUM ('PENDING', 'APPROVED', 'REJECTED');
CREATE TYPE message_kind_enum AS ENUM ('TEXT', 'FILE');
CREATE TYPE push_provider_enum AS ENUM ('FCM');
CREATE TYPE push_outbox_kind_enum AS ENUM ('MESSAGE_NEW');
CREATE TYPE push_outbox_status_enum AS ENUM ('PENDING', 'PROCESSING', 'COMPLETED', 'FAILED');

CREATE TABLE users (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  username varchar(32) NOT NULL UNIQUE,
  display_name varchar(64) NOT NULL,
  password_hash varchar(255) NOT NULL,
  avatar_version integer NULL CHECK (avatar_version IS NULL OR avatar_version > 0),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE user_avatars (
  user_id uuid PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
  storage_key char(64) NOT NULL UNIQUE,
  content_type varchar(64) NOT NULL,
  size integer NOT NULL CHECK (size > 0),
  sha256 char(64) NOT NULL,
  version integer NOT NULL CHECK (version > 0),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE devices (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  name varchar(80) NOT NULL,
  platform device_platform_enum NOT NULL,
  encryption_public_key varchar(64) NOT NULL,
  signing_public_key varchar(64) NOT NULL,
  last_seen_at timestamptz NULL,
  revoked_at timestamptz NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT UQ_devices_user_encryption_key UNIQUE (user_id, encryption_public_key),
  CONSTRAINT UQ_devices_user_signing_key UNIQUE (user_id, signing_public_key)
);
CREATE INDEX IDX_devices_user_active ON devices(user_id, revoked_at);

CREATE TABLE sessions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  device_id uuid NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
  refresh_token_hash char(64) NOT NULL UNIQUE,
  expires_at timestamptz NOT NULL,
  last_used_at timestamptz NULL,
  revoked_at timestamptz NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IDX_sessions_user_device ON sessions(user_id, device_id);

CREATE TABLE friendships (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  pair_key varchar(73) NOT NULL UNIQUE,
  requester_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  addressee_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  status friendship_status_enum NOT NULL,
  responded_at timestamptz NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (requester_id <> addressee_id)
);
CREATE INDEX IDX_friendships_addressee_status ON friendships(addressee_id, status);
CREATE INDEX IDX_friendships_requester_status ON friendships(requester_id, status);

CREATE TABLE friend_remarks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  friendship_id uuid NOT NULL REFERENCES friendships(id) ON DELETE CASCADE,
  owner_user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  remark varchar(64) NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT UQ_friend_remarks_owner_friendship UNIQUE (friendship_id, owner_user_id)
);
CREATE INDEX IDX_friend_remarks_owner ON friend_remarks(owner_user_id, friendship_id);

CREATE TABLE friend_invites (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  inviter_user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  token_hash char(64) NOT NULL UNIQUE,
  expires_at timestamptz NOT NULL,
  single_use boolean NOT NULL,
  revoked_at timestamptz NULL,
  consumed_at timestamptz NULL,
  consumed_by_user_id uuid NULL REFERENCES users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IDX_friend_invites_inviter_expiry ON friend_invites(inviter_user_id, expires_at);

CREATE TABLE conversations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  type conversation_type_enum NOT NULL DEFAULT 'DIRECT',
  -- Friendship pair key for DIRECT; NULL for GROUP (circles).
  direct_key varchar(73) NULL UNIQUE,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE conversation_members (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  conversation_id uuid NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  role conversation_role_enum NOT NULL DEFAULT 'MEMBER',
  circle_access_level smallint NOT NULL DEFAULT 0 CHECK (circle_access_level BETWEEN 0 AND 3),
  joined_at timestamptz NOT NULL DEFAULT now(),
  cleared_at timestamptz(3) NULL,
  CONSTRAINT UQ_conversation_members_pair UNIQUE (conversation_id, user_id)
);
CREATE INDEX IDX_conversation_members_user ON conversation_members(user_id);

CREATE TABLE messages (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  client_message_id uuid NOT NULL,
  conversation_id uuid NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
  sender_user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  sender_device_id uuid NOT NULL REFERENCES devices(id) ON DELETE RESTRICT,
  kind message_kind_enum NOT NULL,
  encrypted_payload text NOT NULL,
  signature text NOT NULL,
  protocol_version varchar(16) NOT NULL,
  created_at timestamptz(3) NOT NULL DEFAULT now(),
  recalled_at timestamptz(3) NULL,
  deleted_at timestamptz(3) NULL,
  edited_at timestamptz(3) NULL,
  CONSTRAINT UQ_messages_sender_client_id UNIQUE (sender_device_id, client_message_id)
);

CREATE TABLE message_hides (
  user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  message_id uuid NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, message_id)
);
CREATE INDEX IDX_message_hides_message ON message_hides(message_id);
CREATE INDEX IDX_messages_conversation_cursor ON messages(conversation_id, created_at, id);

CREATE TABLE message_envelopes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  message_id uuid NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
  recipient_device_id uuid NOT NULL REFERENCES devices(id) ON DELETE RESTRICT,
  wrapped_key text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT UQ_message_envelopes_recipient UNIQUE (message_id, recipient_device_id)
);
CREATE INDEX IDX_message_envelopes_device ON message_envelopes(recipient_device_id, message_id);

CREATE TABLE message_receipts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  message_id uuid NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
  recipient_user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  delivered_at timestamptz NULL,
  read_at timestamptz NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT UQ_message_receipts_recipient UNIQUE (message_id, recipient_user_id),
  CHECK (read_at IS NULL OR delivered_at IS NOT NULL)
);
CREATE INDEX IDX_message_receipts_recipient_unread
  ON message_receipts(recipient_user_id, message_id)
  WHERE read_at IS NULL;

CREATE TABLE encrypted_files (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  conversation_id uuid NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
  uploader_user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  uploader_device_id uuid NOT NULL REFERENCES devices(id) ON DELETE RESTRICT,
  storage_key char(64) NOT NULL UNIQUE,
  sha256 char(64) NOT NULL,
  size integer NOT NULL CHECK (size > 0),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IDX_encrypted_files_conversation ON encrypted_files(conversation_id, created_at);

CREATE TABLE push_registrations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  device_id uuid NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
  session_id uuid NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
  provider push_provider_enum NOT NULL,
  token_hash char(64) NOT NULL UNIQUE,
  token_ciphertext bytea NOT NULL,
  token_iv bytea NOT NULL CHECK (octet_length(token_iv) = 12),
  token_tag bytea NOT NULL CHECK (octet_length(token_tag) = 16),
  invalidated_at timestamptz NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT UQ_push_registrations_device_provider UNIQUE (device_id, provider)
);
CREATE INDEX IDX_push_registrations_user_active ON push_registrations(user_id, invalidated_at);

CREATE TABLE push_outbox (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  kind push_outbox_kind_enum NOT NULL,
  aggregate_id uuid NOT NULL,
  recipient_user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  payload jsonb NOT NULL,
  status push_outbox_status_enum NOT NULL,
  attempts integer NOT NULL DEFAULT 0 CHECK (attempts >= 0),
  available_at timestamptz NOT NULL,
  locked_at timestamptz NULL,
  last_error_code varchar(128) NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT UQ_push_outbox_kind_aggregate_recipient
    UNIQUE (kind, aggregate_id, recipient_user_id)
);
CREATE INDEX IDX_push_outbox_claim ON push_outbox(status, available_at, created_at);
CREATE INDEX IDX_push_outbox_stale ON push_outbox(status, locked_at);

-- Circles: GROUP conversations with discovery metadata. Circle chat messages use
-- the E2EE messages/message_envelopes tables above; posts and comments are
-- server-readable community content.
CREATE TABLE circles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  conversation_id uuid NOT NULL UNIQUE REFERENCES conversations(id) ON DELETE CASCADE,
  name varchar(40) NOT NULL CHECK (length(btrim(name)) > 0),
  description varchar(300) NOT NULL DEFAULT '',
  visibility circle_visibility_enum NOT NULL,
  join_mode circle_join_mode_enum NOT NULL,
  owner_user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IDX_circles_visibility_created ON circles(visibility, created_at);

CREATE TABLE circle_join_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  circle_id uuid NOT NULL REFERENCES circles(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  message varchar(200) NOT NULL DEFAULT '',
  status circle_join_request_status_enum NOT NULL,
  responder_user_id uuid NULL REFERENCES users(id) ON DELETE SET NULL,
  responded_at timestamptz NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT UQ_circle_join_requests_user UNIQUE (circle_id, user_id)
);
CREATE INDEX IDX_circle_join_requests_status
  ON circle_join_requests(circle_id, status, created_at);

CREATE TABLE circle_posts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  circle_id uuid NOT NULL REFERENCES circles(id) ON DELETE CASCADE,
  author_user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  body text CHECK (char_length(body) BETWEEN 1 AND 4000),
  access_level smallint CHECK (access_level BETWEEN 0 AND 3),
  sender_device_id uuid REFERENCES devices(id) ON DELETE RESTRICT,
  encrypted_payload text,
  signature text,
  created_at timestamptz(3) NOT NULL DEFAULT now(),
  CONSTRAINT circle_posts_content CHECK (
    (coalesce(access_level, 0) = 0 AND body IS NOT NULL AND sender_device_id IS NULL
      AND encrypted_payload IS NULL AND signature IS NULL)
    OR (coalesce(access_level, 0) BETWEEN 1 AND 3 AND body IS NULL AND sender_device_id IS NOT NULL
      AND encrypted_payload IS NOT NULL AND signature IS NOT NULL)
  )
);
CREATE INDEX IDX_circle_posts_cursor ON circle_posts(circle_id, created_at, id);
CREATE INDEX idx_circle_posts_level_cursor ON circle_posts(circle_id, access_level, created_at, id);

CREATE TABLE circle_post_envelopes (
  post_id uuid NOT NULL REFERENCES circle_posts(id) ON DELETE CASCADE,
  recipient_device_id uuid NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
  wrapped_key text NOT NULL,
  PRIMARY KEY (post_id, recipient_device_id)
);
CREATE INDEX idx_circle_post_envelopes_device ON circle_post_envelopes(recipient_device_id, post_id);

CREATE TABLE circle_comments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  post_id uuid NOT NULL REFERENCES circle_posts(id) ON DELETE CASCADE,
  author_user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  body varchar(1000) NOT NULL CHECK (char_length(body) >= 1),
  created_at timestamptz(3) NOT NULL DEFAULT now()
);
CREATE INDEX IDX_circle_comments_cursor ON circle_comments(post_id, created_at, id);

CREATE TABLE short_videos (
  id uuid PRIMARY KEY,
  author_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  caption varchar(200) NOT NULL,
  tags varchar(24)[] NOT NULL DEFAULT '{}',
  duration_ms integer NOT NULL CHECK (duration_ms BETWEEN 1 AND 180000),
  created_at timestamptz(3) NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX idx_short_videos_created ON short_videos(created_at, id);

CREATE TABLE short_video_media (
  video_id uuid PRIMARY KEY REFERENCES short_videos(id) ON DELETE CASCADE,
  bytes bytea CHECK (octet_length(bytes) BETWEEN 1 AND 26214400),
  storage_key uuid UNIQUE,
  size integer NOT NULL CHECK (size = octet_length(bytes)),
  CONSTRAINT short_video_media_source CHECK ((bytes IS NULL) <> (storage_key IS NULL)),
  CONSTRAINT short_video_media_length CHECK (size BETWEEN 1 AND 1073741824)
);

CREATE TABLE short_video_reactions (
  user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  video_id uuid NOT NULL REFERENCES short_videos(id) ON DELETE CASCADE,
  kind varchar(4) NOT NULL CHECK (kind IN ('like', 'save')),
  PRIMARY KEY (user_id, video_id, kind)
);
CREATE INDEX idx_short_video_reactions_video ON short_video_reactions(video_id, kind);

CREATE TABLE short_video_follows (
  user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  author_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  CHECK (user_id <> author_id),
  PRIMARY KEY (user_id, author_id)
);

CREATE TABLE short_video_comments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  video_id uuid NOT NULL REFERENCES short_videos(id) ON DELETE CASCADE,
  author_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  body varchar(500) NOT NULL,
  created_at timestamptz(3) NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX idx_short_video_comments_video ON short_video_comments(video_id, created_at, id);

CREATE TABLE short_video_views (
  user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  video_id uuid NOT NULL REFERENCES short_videos(id) ON DELETE CASCADE,
  milestone smallint NOT NULL CHECK (milestone IN (1, 2)),
  created_at timestamptz(3) NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (user_id, video_id, milestone)
);
CREATE INDEX idx_short_video_views_user_recent ON short_video_views(user_id, created_at);

-- Upgrade scripts in infrastructure/postgres/migrations record themselves here.
-- A fresh install already contains every migration listed below.
CREATE TABLE schema_migrations (
  version varchar(64) PRIMARY KEY,
  applied_at timestamptz NOT NULL DEFAULT now()
);
INSERT INTO schema_migrations (version) VALUES ('002-circles');
INSERT INTO schema_migrations (version) VALUES ('005-short-videos');
INSERT INTO schema_migrations (version) VALUES ('006-short-video-storage');
INSERT INTO schema_migrations (version) VALUES ('007-circle-message-access');
