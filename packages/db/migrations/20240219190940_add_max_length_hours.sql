-- +goose Up
-- +goose StatementBegin

-- Modify "tiers" table
ALTER TABLE "public"."tiers" ADD COLUMN IF NOT EXISTS "max_length_hours" bigint NULL;

-- Update existing records (changed from 1 to 24 hours)
UPDATE "public"."tiers" SET "max_length_hours" = 24 WHERE "max_length_hours" IS NULL;

-- Make max_length_hours NOT NULL with DEFAULT value of 24 hours
ALTER TABLE "public"."tiers" ALTER COLUMN "max_length_hours" SET NOT NULL;
ALTER TABLE "public"."tiers" ALTER COLUMN "max_length_hours" SET DEFAULT 24;

-- +goose StatementEnd

-- +goose Down
-- +goose StatementBegin
-- +goose StatementEnd
