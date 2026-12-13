DO $$ BEGIN RAISE NOTICE 'dropping function apply_customers'; END $$;
DROP FUNCTION IF EXISTS apply_customers(jsonb, bigint);

DO $$ BEGIN RAISE NOTICE 'dropping function get_watermark'; END $$;
DROP FUNCTION IF EXISTS get_watermark(text);

DO $$ BEGIN RAISE NOTICE 'dropping table sync_watermark'; END $$;
DROP TABLE IF EXISTS sync_watermark;

DO $$ BEGIN RAISE NOTICE 'creating table sync_watermark'; END $$;
-- where each sync direction stopped
CREATE TABLE sync_watermark (
	direction		text			NOT NULL PRIMARY KEY
  , last_version	bigint			NOT NULL
  , updated_at		timestamptz		NOT NULL DEFAULT now()
);
DO $$ BEGIN RAISE NOTICE 'done creating table sync_watermark'; END $$;

DO $$ BEGIN RAISE NOTICE 'creating function get_watermark'; END $$;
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
DO $$ BEGIN RAISE NOTICE 'done creating function get_watermark'; END $$;

DO $$ BEGIN RAISE NOTICE 'creating function apply_customers'; END $$;
-- apply a CRM batch and move the watermark, all in one transaction
CREATE FUNCTION apply_customers (
	p_changes		jsonb
  , p_to_ver		bigint
)
RETURNS integer
LANGUAGE plpgsql AS $$ DECLARE
	v_rows	integer;
BEGIN

	-- tag our writes so they don't echo back to SQL Server
	PERFORM set_config('app.source', 'sync', true);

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
		  , crm_change."AddressLine1"
		  , crm_change."AddressLine2"
		  , crm_change."PostalCode"
		  , crm_change."CreditLimit"
		  , crm_change."IsOnCreditHold"
		  , crm_change."PaymentDays"
		FROM
			crm_change
		WHERE
			crm_change."op" != 'D'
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
DO $$ BEGIN RAISE NOTICE 'done creating function apply_customers'; END $$