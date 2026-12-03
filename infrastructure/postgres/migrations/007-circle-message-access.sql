ALTER TABLE conversation_members
  ADD COLUMN IF NOT EXISTS circle_access_level smallint NOT NULL DEFAULT 0
    CHECK (circle_access_level BETWEEN 0 AND 3);

UPDATE conversation_members member
SET circle_access_level = 3
FROM circles circle
WHERE member.conversation_id = circle.conversation_id
  AND member.user_id = circle.owner_user_id;

UPDATE circles SET join_mode = 'OPEN' WHERE join_mode <> 'OPEN';

ALTER TABLE circle_posts
  ALTER COLUMN body DROP NOT NULL,
  ADD COLUMN IF NOT EXISTS access_level smallint CHECK (access_level BETWEEN 0 AND 3),
  ADD COLUMN IF NOT EXISTS sender_device_id uuid REFERENCES devices(id) ON DELETE RESTRICT,
  ADD COLUMN IF NOT EXISTS encrypted_payload text,
  ADD COLUMN IF NOT EXISTS signature text,
  DROP CONSTRAINT IF EXISTS circle_posts_content,
  ADD CONSTRAINT circle_posts_content CHECK (
    (coalesce(access_level, 0) = 0 AND body IS NOT NULL AND sender_device_id IS NULL
      AND encrypted_payload IS NULL AND signature IS NULL)
    OR (coalesce(access_level, 0) BETWEEN 1 AND 3 AND body IS NULL AND sender_device_id IS NOT NULL
      AND encrypted_payload IS NOT NULL AND signature IS NOT NULL)
  );

CREATE INDEX IF NOT EXISTS idx_circle_posts_level_cursor ON circle_posts(circle_id, access_level, created_at, id);

CREATE TABLE IF NOT EXISTS circle_post_envelopes (
  post_id uuid NOT NULL REFERENCES circle_posts(id) ON DELETE CASCADE,
  recipient_device_id uuid NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
  wrapped_key text NOT NULL,
  PRIMARY KEY (post_id, recipient_device_id)
);
CREATE INDEX IF NOT EXISTS idx_circle_post_envelopes_device ON circle_post_envelopes(recipient_device_id, post_id);
