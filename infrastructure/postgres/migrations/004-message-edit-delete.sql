-- Edit, delete-for-everyone, delete-for-me and clear-history.
-- deleted_at: the sender removed the message for every member (content erased).
-- edited_at:  the sender replaced the ciphertext and envelopes.
ALTER TABLE messages ADD COLUMN IF NOT EXISTS deleted_at timestamptz(3) NULL;
ALTER TABLE messages ADD COLUMN IF NOT EXISTS edited_at timestamptz(3) NULL;

-- Per-user "delete for me"; synced to all of that user's devices.
CREATE TABLE IF NOT EXISTS message_hides (
  user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  message_id uuid NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, message_id)
);
CREATE INDEX IF NOT EXISTS IDX_message_hides_message ON message_hides(message_id);

-- Per-user "clear chat history": messages at or before this instant are hidden.
ALTER TABLE conversation_members ADD COLUMN IF NOT EXISTS cleared_at timestamptz(3) NULL;
