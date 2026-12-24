-- dwp #187: gear_kinds gets a plural label and a rank, so the apps'
-- Equipment pages show a tab per kind without the kinds in their code.
ALTER TABLE gear_kinds ADD COLUMN IF NOT EXISTS plural VARCHAR;
ALTER TABLE gear_kinds ADD COLUMN IF NOT EXISTS rank INTEGER;
UPDATE gear_kinds SET plural = "name" || 's' WHERE plural IS NULL;
UPDATE gear_kinds SET rank = CASE kind
    WHEN 'foil' THEN 10 WHEN 'tail' THEN 20 WHEN 'board' THEN 30
    WHEN 'wing' THEN 40 WHEN 'parawing' THEN 50 WHEN 'kite' THEN 60 END
  WHERE rank IS NULL;
