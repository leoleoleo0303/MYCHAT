ALTER TABLE short_video_media
  ALTER COLUMN bytes DROP NOT NULL,
  ADD COLUMN IF NOT EXISTS storage_key uuid UNIQUE,
  DROP CONSTRAINT IF EXISTS short_video_media_source,
  DROP CONSTRAINT IF EXISTS short_video_media_length,
  ADD CONSTRAINT short_video_media_source CHECK ((bytes IS NULL) <> (storage_key IS NULL)),
  ADD CONSTRAINT short_video_media_length CHECK (size BETWEEN 1 AND 1073741824);
