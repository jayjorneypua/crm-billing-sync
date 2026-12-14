DROP FUNCTION IF EXISTS resolve_conflict(bigint, text);

-- close a conflict, the winner's version ends up on both sides after the next sync
-- returns true when CRM has to resend its version (run sync.ResendCustomer)
CREATE FUNCTION resolve_conflict (
	p_conflict_id	bigint
  , p_winner		text  -- crm or billing
)
RETURNS boolean
LANGUAGE plpgsql AS $$ DECLARE
	v_customer_id		integer;
    v_conflict_type		text;
	v_billing_row_ver	bigint;
	v_billing_has_row	boolean;
BEGIN
	
	IF p_winner NOT IN ('crm', 'billing') THEN
		RAISE EXCEPTION 'winner must be crm or billing, got %', p_winner;
	END IF;

	UPDATE sync_conflict
	SET	
		resolved_at = now()
	WHERE
		conflict_id = p_conflict_id
	AND resolved_at IS NULL
	RETURNING
		customer_id
	  , conflict_type
	INTO
		v_customer_id
	  , v_conflict_type;

	IF v_customer_id IS NULL THEN
		RAISE EXCEPTION 'conflict % not found or already resolved', p_conflict_id;
	END IF;

	SELECT
		row_ver
	INTO
		v_billing_row_ver
	FROM
		customer
	WHERE
		customer_id = v_customer_id;

	v_billing_has_row := FOUND;

	IF p_winner = 'billing' THEN
		-- queue billing's version for CRM: U if billing kept the row, D if it deleted it
		INSERT INTO customer_change (customer_id, operation, row_ver, source)
		VALUES (
			v_customer_id
		  , CASE WHEN v_billing_has_row THEN 'U' ELSE 'D' END
		  , coalesce(v_billing_row_ver, 0)
		  , 'resolve'
		);
		RETURN false;
	END IF;
	
	-- CRM wins and CRM had deleted it: billing drops its copy, tagged so it doesn't echo
	IF v_conflict_type = 'delete_vs_edit' AND v_billing_has_row THEN
		PERFORM set_config('app.source', 'sync', true);
		DELETE FROM customer
		WHERE
			customer_id = v_customer_id;
		RETURN false;
	END IF;

	-- CRM wins and still has the row: CRM has to resend its version
	RETURN true;

END
$$;
