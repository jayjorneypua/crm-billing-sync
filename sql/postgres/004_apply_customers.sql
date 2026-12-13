DROP FUNCTION IF EXISTS apply_customers(jsonb, bigint);
DROP FUNCTION IF EXISTS apply_customers(jsonb, bigint, bigint);

DROP FUNCTION IF EXISTS get_watermark(text);

DROP TABLE IF EXISTS sync_watermark;

-- where each sync direction stopped
CREATE TABLE sync_watermark (
	direction		text			NOT NULL PRIMARY KEY
  , last_version	bigint			NOT NULL
  , updated_at		timestamptz		NOT NULL DEFAULT now()
);

-- NULL = never synced, app does a full load
CREATE FUNCTION get_watermark (
	p_direction		text
)
RETURNS bigint
LANGUAGE sql STABLE AS $$
	SELECT
		last_version
	FROM
		sync_watermark
	WHERE
		direction = p_direction
$$;

-- apply a CRM batch and move the watermark, all in one transaction
CREATE FUNCTION apply_customers (
	p_changes		jsonb
  , p_to_ver		bigint
  , p_billing_since bigint
)
RETURNS integer
LANGUAGE plpgsql AS $$ DECLARE
	v_rows	integer;
BEGIN

	-- tag our writes so they don't echo back to SQL Server
	PERFORM set_config('app.source', 'sync', true);

		-- one side deleted the customer, the other edited it: log it, nobody wins
	INSERT INTO sync_conflict (customer_id, conflict_type)
	SELECT
		crm_row."CustomerID"
	  , 'delete_vs_edit'
	FROM
		jsonb_to_recordset(coalesce(p_changes, '[]'::jsonb)) AS crm_row (
			"op"			text
		  , "CustomerID"	integer
		)
	LEFT JOIN customer AS billing_customer
		ON billing_customer.customer_id = crm_row."CustomerID"
	WHERE
		-- CRM deleted it and billing still has it, or CRM edited it and billing deleted it
		(
			(crm_row."op" = 'D' AND billing_customer.customer_id IS NOT NULL)
			OR (crm_row."op" = 'U' AND billing_customer.customer_id IS NULL)
		)
		-- billing did the other half and hasn't sent it to CRM yet
		AND EXISTS (
			SELECT 1
			FROM customer_change AS billing_change
			WHERE
				billing_change.customer_id = crm_row."CustomerID"
				AND billing_change.change_id > coalesce(p_billing_since, 0)
				AND billing_change.source = 'user'
				AND billing_change.operation = CASE WHEN crm_row."op" = 'D' THEN 'U' ELSE 'D' END
		)
		AND NOT EXISTS (
			SELECT 1
			FROM sync_conflict AS frozen_conflict
			WHERE
				frozen_conflict.customer_id = crm_row."CustomerID"
				AND frozen_conflict.conflict_type = 'delete_vs_edit'
				AND frozen_conflict.resolved_at IS NULL
		);

	-- both sides changed the address since the last sync: log it, nobody wins
	INSERT INTO sync_conflict (
		customer_id
	  , crm_address_line1
	  , crm_address_line2
	  , crm_postal_code
	  , billing_address_line1
	  , billing_address_line2
	  , billing_postal_code
	  , conflict_type
	)
	SELECT
		crm_row."CustomerID"
	  , crm_row."AddressLine1"
	  , crm_row."AddressLine2"
	  , crm_row."PostalCode"
	  , billing_customer.address_line1
	  , billing_customer.address_line2
	  , billing_customer.postal_code
	  , 'address'
	FROM
		jsonb_to_recordset(coalesce(p_changes, '[]'::jsonb)) AS crm_row (
			"op"				text
		  , "CustomerID"		integer
		  , "AddressLine1"		varchar(60)
		  , "AddressLine2"		varchar(60)
		  , "PostalCode"		varchar(10)
		  , "SharedChanged"		boolean
		)
	JOIN customer AS billing_customer
		ON billing_customer.customer_id = crm_row."CustomerID"
	WHERE
		crm_row."op" = 'U'
		AND crm_row."SharedChanged"
		-- same address on both sides is not a conflict
		AND (crm_row."AddressLine1", crm_row."AddressLine2", crm_row."PostalCode")
			IS DISTINCT FROM
			(billing_customer.address_line1, billing_customer.address_line2, billing_customer.postal_code)
		-- billing changed the address too and hasn't sent it to CRM yet
		AND EXISTS (
			SELECT 1
			FROM customer_change AS billing_change
			WHERE
				billing_change.customer_id = crm_row."CustomerID"
				AND billing_change.change_id > coalesce(p_billing_since, 0)
				AND billing_change.source = 'user'
				AND billing_change.changed_cols && ARRAY['address_line1', 'address_line2', 'postal_code']
		)
		-- already logged and still open
		AND NOT EXISTS (
			SELECT 1
			FROM sync_conflict AS open_conflict
			WHERE
				open_conflict.customer_id = crm_row."CustomerID"
				AND open_conflict.resolved_at IS NULL
				AND open_conflict.conflict_type = 'address'
		);


	WITH crm_change AS (
		SELECT
			*
		FROM
			jsonb_to_recordset(coalesce(p_changes, '[]'::jsonb)) AS crm_row (
				"op"				text
			  , "CustomerID"		integer
			  , "CustomerName"		varchar(100)
			  , "PhoneNumber"		varchar(20)
			  , "WebsiteURL"		varchar(256)
			  , "AddressLine1"		varchar(60)
			  , "AddressLine2"		varchar(60)
			  , "PostalCode"		varchar(10)
			  , "CreditLimit"		numeric(18,2)
			  , "IsOnCreditHold"	boolean
			  , "PaymentDays"		integer
			)
	)
	, deleted_customer AS (
		DELETE FROM customer
		USING crm_change
		WHERE
			crm_change."op" = 'D'
			AND customer.customer_id = crm_change."CustomerID"
			-- open delete vs edit conflict: keep the row until someone resolves it
			AND NOT EXISTS (
				SELECT 1
				FROM sync_conflict AS frozen_conflict
				WHERE
					frozen_conflict.customer_id = crm_change."CustomerID"
					AND frozen_conflict.conflict_type = 'delete_vs_edit'
					AND frozen_conflict.resolved_at IS NULL
			)
		RETURNING 1
	)
	, upserted_customer AS (
		INSERT INTO customer (
			customer_id
		  , customer_name
		  , phone_number
		  , website_url
		  , address_line1
		  , address_line2
		  , postal_code
		  , credit_limit
		  , is_on_credit_hold
		  , payment_days
		)
		SELECT
			crm_change."CustomerID"
		  , crm_change."CustomerName"
		  , crm_change."PhoneNumber"
		  , crm_change."WebsiteURL"
		  -- open conflict: billing keeps its address until someone resolves it
		  , CASE WHEN open_conflict.customer_id IS NULL THEN crm_change."AddressLine1" ELSE billing_customer.address_line1 END
		  , CASE WHEN open_conflict.customer_id IS NULL THEN crm_change."AddressLine2" ELSE billing_customer.address_line2 END
		  , CASE WHEN open_conflict.customer_id IS NULL THEN crm_change."PostalCode" ELSE billing_customer.postal_code END
		  , crm_change."CreditLimit"
		  , crm_change."IsOnCreditHold"
		  , crm_change."PaymentDays"
		FROM
			crm_change
		LEFT JOIN customer AS billing_customer
			ON billing_customer.customer_id = crm_change."CustomerID"
		LEFT JOIN sync_conflict AS open_conflict
			ON open_conflict.customer_id = crm_change."CustomerID"
			AND open_conflict.resolved_at IS NULL
			AND open_conflict.conflict_type = 'address'
		WHERE
			crm_change."op" != 'D'
			-- open delete vs edit conflict: don't bring back a row billing deleted
			AND NOT EXISTS (
				SELECT 1
				FROM sync_conflict AS frozen_conflict
				WHERE
					frozen_conflict.customer_id = crm_change."CustomerID"
					AND frozen_conflict.conflict_type = 'delete_vs_edit'
					AND frozen_conflict.resolved_at IS NULL
			)
		-- existing row: take only CRM-owned and shared fields, billing keeps its credit fields
		ON CONFLICT (customer_id) DO UPDATE
		SET
			customer_name	= EXCLUDED.customer_name
		  , phone_number	= EXCLUDED.phone_number
		  , website_url		= EXCLUDED.website_url
		  , address_line1	= EXCLUDED.address_line1
		  , address_line2	= EXCLUDED.address_line2
		  , postal_code		= EXCLUDED.postal_code
		-- skip writes that change nothing
		WHERE
			(customer.customer_name, customer.phone_number, customer.website_url
		   , customer.address_line1, customer.address_line2, customer.postal_code)
			IS DISTINCT FROM
			(EXCLUDED.customer_name, EXCLUDED.phone_number, EXCLUDED.website_url
		   , EXCLUDED.address_line1, EXCLUDED.address_line2, EXCLUDED.postal_code)
		RETURNING 1
	)
	, changed_row_count AS (
		SELECT count(*) AS row_count FROM deleted_customer
		UNION ALL
		SELECT count(*) AS row_count FROM upserted_customer
	)

	SELECT
		sum(row_count)
	INTO
		v_rows
	FROM
		changed_row_count;

	INSERT INTO sync_watermark (direction, last_version)
	VALUES ('crm_to_billing', p_to_ver)
	ON CONFLICT (direction) DO UPDATE
	SET
		last_version	= EXCLUDED.last_version
	  , updated_at		= now();

	RETURN v_rows;

END
$$;
