DO $$ BEGIN RAISE NOTICE 'dropping function customer_log_change and its triggers'; END $$;
DROP FUNCTION IF EXISTS customer_log_change() CASCADE;

DO $$ BEGIN RAISE NOTICE 'dropping function customer_bump_ver and its trigger'; END $$;
DROP FUNCTION IF EXISTS customer_bump_ver() CASCADE;

DO $$ BEGIN RAISE NOTICE 'dropping table customer_change'; END $$;
DROP TABLE IF EXISTS customer_change;

DO $$ BEGIN RAISE NOTICE 'creating table customer_change'; END $$;
CREATE TABLE customer_change (
	change_id		bigint			GENERATED ALWAYS AS IDENTITY PRIMARY KEY
  , customer_id		integer			NOT NULL
  , operation		char(1)			NOT NULL
  , row_ver			bigint			NOT NULL
  , changed_cols	text[]			NULL
  , source			text			NOT NULL
  , changed_at		timestamptz		NOT NULL DEFAULT now()
);
DO $$ BEGIN RAISE NOTICE 'done creating table customer_change'; END $$;

DO $$ BEGIN RAISE NOTICE 'creating function customer_bump_ver'; END $$;
-- bump row_ver on every real change
CREATE FUNCTION customer_bump_ver ()
RETURNS trigger
LANGUAGE plpgsql AS $$ BEGIN

	NEW.row_ver := OLD.row_ver + 1;
	RETURN NEW;

END
$$;
DO $$ BEGIN RAISE NOTICE 'done creating function customer_bump_ver'; END $$;

DO $$ BEGIN RAISE NOTICE 'creating function customer_log_change'; END $$;
-- write each change to the log, with the columns that changed
CREATE FUNCTION customer_log_change ()
RETURNS trigger
LANGUAGE plpgsql AS $$ DECLARE
	v_source			text := coalesce(nullif(current_setting('app.source', true), ''), 'user');
	v_changed_columns	text[];
BEGIN

	IF TG_OP = 'DELETE' THEN
		INSERT INTO customer_change (customer_id, operation, row_ver, source)
		VALUES (OLD.customer_id, 'D', OLD.row_ver, v_source);
		RETURN OLD;
	END IF;

	IF TG_OP = 'UPDATE' THEN
		SELECT
			array_agg(new_value.key ORDER BY new_value.key)
		INTO
			v_changed_columns
		FROM
			jsonb_each(to_jsonb(NEW)) AS new_value
		JOIN jsonb_each(to_jsonb(OLD)) AS old_value
			ON old_value.key = new_value.key
		WHERE
			new_value.value IS DISTINCT FROM old_value.value
			AND new_value.key != 'row_ver';
	END IF;

	INSERT INTO customer_change (customer_id, operation, row_ver, changed_cols, source)
	VALUES (NEW.customer_id, left(TG_OP, 1), NEW.row_ver, v_changed_columns, v_source);
	RETURN NEW;

END
$$;
DO $$ BEGIN RAISE NOTICE 'done creating function customer_log_change'; END $$;

DO $$ BEGIN RAISE NOTICE 'creating trigger trg_customer_bump_ver'; END $$;
-- skip updates that change nothing
CREATE TRIGGER trg_customer_bump_ver
BEFORE UPDATE ON customer
FOR EACH ROW
WHEN (OLD.* IS DISTINCT FROM NEW.*)
EXECUTE FUNCTION customer_bump_ver();
DO $$ BEGIN RAISE NOTICE 'done creating trigger trg_customer_bump_ver'; END $$;

DO $$ BEGIN RAISE NOTICE 'creating trigger trg_customer_log_ins_del'; END $$;
CREATE TRIGGER trg_customer_log_ins_del
AFTER INSERT OR DELETE ON customer
FOR EACH ROW
EXECUTE FUNCTION customer_log_change();
DO $$ BEGIN RAISE NOTICE 'done creating trigger trg_customer_log_ins_del'; END $$;

DO $$ BEGIN RAISE NOTICE 'creating trigger trg_customer_log_upd'; END $$;
CREATE TRIGGER trg_customer_log_upd
AFTER UPDATE ON customer
FOR EACH ROW
WHEN (OLD.* IS DISTINCT FROM NEW.*)
EXECUTE FUNCTION customer_log_change();
DO $$ BEGIN RAISE NOTICE 'done creating trigger trg_customer_log_upd'; END $$