-- What each app edit is of (dwp #175): run, gear or rider. Before
-- edits said, it was implied by the run id and the field.
ALTER TABLE app_edits ADD COLUMN IF NOT EXISTS subject VARCHAR;
UPDATE app_edits SET subject = CASE
    WHEN run IS NOT NULL THEN 'run'
    WHEN split_part(field, ':', 1) = 'gear-item' THEN 'gear'
    ELSE 'rider' END
  WHERE subject IS NULL;
