CREATE TABLE IF NOT EXISTS customer_change
(
    change_id     bigint       GENERATED ALWAYS AS IDENTITY PRIMARY KEY
  , customer_id   integer      NOT NULL
  , operation     char(1)      NOT NULL
  , row_ver       bigint       NOT NULL
  , changed_cols  text[]       NULL
  , source        text         NOT NULL
  , changed_at    timestamptz  NOT NULL DEFAULT now()
);

-- bump row_ver on every real change
CREATE OR REPLACE FUNCTION customer_bump_ver() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    NEW.row_ver := OLD.row_ver + 1;
    RETURN NEW;
END;
$$;

-- write each change to the log, with the columns that changed
CREATE OR REPLACE FUNCTION customer_log_change() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    v_source text := coalesce(nullif(current_setting('app.source', true), ''), 'user');
    v_cols   text[];
BEGIN
    IF TG_OP = 'DELETE' THEN
        INSERT INTO customer_change (customer_id, operation, row_ver, source)
        VALUES (OLD.customer_id, 'D', OLD.row_ver, v_source);
        RETURN OLD;
    END IF;

    IF TG_OP = 'UPDATE' THEN
        SELECT array_agg(n.key ORDER BY n.key)
        INTO v_cols
        FROM jsonb_each(to_jsonb(NEW)) AS n
        JOIN jsonb_each(to_jsonb(OLD)) AS o ON o.key = n.key
        WHERE n.value IS DISTINCT FROM o.value
          AND n.key <> 'row_ver';
    END IF;

    INSERT INTO customer_change (customer_id, operation, row_ver, changed_cols, source)
    VALUES (NEW.customer_id, left(TG_OP, 1), NEW.row_ver, v_cols, v_source);
    RETURN NEW;
END;
$$;

-- skip updates that change nothing
CREATE OR REPLACE TRIGGER trg_customer_bump_ver
BEFORE UPDATE ON customer
FOR EACH ROW
WHEN (OLD.* IS DISTINCT FROM NEW.*)
EXECUTE FUNCTION customer_bump_ver();

CREATE OR REPLACE TRIGGER trg_customer_log_ins_del
AFTER INSERT OR DELETE ON customer
FOR EACH ROW
EXECUTE FUNCTION customer_log_change();

CREATE OR REPLACE TRIGGER trg_customer_log_upd
AFTER UPDATE ON customer
FOR EACH ROW
WHEN (OLD.* IS DISTINCT FROM NEW.*)
EXECUTE FUNCTION customer_log_change();