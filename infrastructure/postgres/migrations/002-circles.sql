-- Upgrade an existing database for circles (group chat + posts/comments).
-- Fresh installs get the same objects from init/001-schema.sql and never run this.
-- Apply once, inside a transaction, after taking a backup:
--   psql -v ON_ERROR_STOP=1 -1 -f infrastructure/postgres/migrations/002-circles.sql
-- Locally: powershell -File tools\local-postgres.ps1 migrate

CREATE TABLE IF NOT EXISTS schema_migrations (
  version varchar(64) PRIMARY KEY,
  applied_at timestamptz NOT NULL DEFAULT now()
);

-- Adding an enum value inside a transaction is allowed (PostgreSQL 12+) as long
-- as the new value is not used before COMMIT; nothing below inserts 'GROUP'.
ALTER TYPE conversation_type_enum ADD VALUE IF NOT EXISTS 'GROUP';

CREATE TYPE conversation_role_enum AS ENUM ('OWNER', 'ADMIN', 'MEMBER');
CREATE TYPE circle_visibility_enum AS ENUM ('PUBLIC', 'PRIVATE');
CREATE TYPE circle_join_mode_enum AS ENUM ('OPEN', 'APPROVAL');
CREATE TYPE circle_join_request_status_enum AS ENUM ('PENDING', 'APPROVED', 'REJECTED');

-- Group conversations have no friendship pair key. UNIQUE still applies to
-- non-NULL values, so direct conversations keep their one-per-pair guarantee.
ALTER TABLE conversations ALTER COLUMN direct_key DROP NOT NULL;

ALTER TABLE conversation_members
  ADD COLUMN role conversation_role_enum NOT NULL DEFAULT 'MEMBER';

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
  body text NOT NULL CHECK (char_length(body) BETWEEN 1 AND 4000),
  created_at timestamptz(3) NOT NULL DEFAULT now()
);
CREATE INDEX IDX_circle_posts_cursor ON circle_posts(circle_id, created_at, id);

CREATE TABLE circle_comments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  post_id uuid NOT NULL REFERENCES circle_posts(id) ON DELETE CASCADE,
  author_user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  body varchar(1000) NOT NULL CHECK (char_length(body) >= 1),
  created_at timestamptz(3) NOT NULL DEFAULT now()
);
CREATE INDEX IDX_circle_comments_cursor ON circle_comments(post_id, created_at, id);

INSERT INTO schema_migrations (version) VALUES ('002-circles');
