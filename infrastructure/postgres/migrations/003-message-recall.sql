-- Message recall: the sender may withdraw a message shortly after sending.
-- The server erases the ciphertext and per-device key envelopes and keeps only
-- metadata, so clients can show "message recalled".
ALTER TABLE messages ADD COLUMN IF NOT EXISTS recalled_at timestamptz(3) NULL;
