DROP FUNCTION IF EXISTS get_check_rows(bigint, bigint);
DROP FUNCTION IF EXISTS check_segment(bigint, bigint);
DROP FUNCTION IF EXISTS get_held_customers();
DROP FUNCTION IF EXISTS get_id_range();
DROP VIEW IF EXISTS customer_check_row;

-- shared fields as the agreed text both sides build the same way
-- decimals with 2 places, boolean as 0/1, NULL as \N, hashed as UTF-8
CREATE VIEW customer_check_row AS
WITH check_text AS (
	SELECT
		customer.customer_id
	  , customer.customer_name::text AS customer_name
	  , customer.phone_number::text AS phone_number
	  , customer.website_url::text AS website_url
	  , customer.address_line1::text AS address_line1
	  , coalesce(customer.address_line2::text, '\N') AS address_line2
	  , customer.postal_code::text AS postal_code
	  , coalesce(customer.credit_limit::numeric(18,2)::text, '\N') AS credit_limit
	  , customer.is_on_credit_hold::int::text AS is_on_credit_hold
	  , customer.payment_days::text AS payment_days
	FROM
		customer
)
SELECT
	check_text.customer_id
  , check_text.customer_name
  , check_text.phone_number
  , check_text.website_url
  , check_text.address_line1
  , check_text.address_line2
  , check_text.postal_code
  , check_text.credit_limit
  , check_text.is_on_credit_hold
  , check_text.payment_days
  , sha256(convert_to(concat_ws(
		'|'
	  , check_text.customer_id
	  , check_text.customer_name
	  , check_text.phone_number
	  , check_text.website_url
	  , check_text.address_line1
	  , check_text.address_line2
	  , check_text.postal_code
	  , check_text.credit_limit
	  , check_text.is_on_credit_hold
	  , check_text.payment_days
	), 'UTF8')) AS row_hash
FROM
	check_text;

-- one fingerprint for a range of IDs: row count, min, max, checksum
CREATE FUNCTION check_segment (
	p_from_id	bigint
  , p_to_id		bigint
)
RETURNS TABLE (row_total bigint, min_id integer, max_id integer, checksum text)
LANGUAGE plpgsql STABLE AS $$ BEGIN
	RETURN QUERY
	SELECT
		count(*)
	  , min(customer_check_row.customer_id)
	  , max(customer_check_row.customer_id)
	  , encode(sha256(convert_to(
			string_agg(encode(customer_check_row.row_hash, 'hex'), '' ORDER BY customer_check_row.customer_id)
		  , 'UTF8'
		)), 'hex')
	FROM
		customer_check_row
	WHERE
		customer_check_row.customer_id >= p_from_id
		AND customer_check_row.customer_id < p_to_id;
END
$$;

-- the rows of a small range, for the field by field compare
CREATE FUNCTION get_check_rows (
	p_from_id	bigint
  , p_to_id		bigint
)
RETURNS TABLE (
	customer_id			integer
  , customer_name		text
  , phone_number		text
  , website_url			text
  , address_line1		text
  , address_line2		text
  , postal_code			text
  , credit_limit		text
  , is_on_credit_hold	text
  , payment_days		text
)
LANGUAGE plpgsql STABLE AS $$ BEGIN
	RETURN QUERY
	SELECT
		customer_check_row.customer_id
	  , customer_check_row.customer_name
	  , customer_check_row.phone_number
	  , customer_check_row.website_url
	  , customer_check_row.address_line1
	  , customer_check_row.address_line2
	  , customer_check_row.postal_code
	  , customer_check_row.credit_limit
	  , customer_check_row.is_on_credit_hold
	  , customer_check_row.payment_days
	FROM
		customer_check_row
	WHERE
		customer_check_row.customer_id >= p_from_id
		AND customer_check_row.customer_id < p_to_id
	ORDER BY
		customer_check_row.customer_id;
END
$$;

-- customers with an open conflict are supposed to differ
CREATE FUNCTION get_held_customers ()
RETURNS TABLE (customer_id integer)
LANGUAGE plpgsql STABLE AS $$ BEGIN
	RETURN QUERY
	SELECT DISTINCT
		sync_conflict.customer_id
	FROM
		sync_conflict
	WHERE
		sync_conflict.resolved_at IS NULL;
END
$$;

-- lowest and highest customer ID, so the check can start with 10 segments
CREATE FUNCTION get_id_range ()
RETURNS TABLE (min_id integer, max_id integer)
LANGUAGE plpgsql STABLE AS $$ BEGIN
	RETURN QUERY
	SELECT
		min(customer.customer_id)
	  , max(customer.customer_id)
	FROM
		customer;
END
$$;