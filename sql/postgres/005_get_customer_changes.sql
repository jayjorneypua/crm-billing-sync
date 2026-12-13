DROP FUNCTION IF EXISTS get_customer_changes(bigint);

-- billing changes for CRM, skips rows the sync itself wrote
CREATE FUNCTION get_customer_changes (
	p_since			bigint
  , OUT to_ver		bigint
  , OUT changes		jsonb
)
LANGUAGE plpgsql STABLE AS $$ BEGIN

	-- take the watermark first, anything newer goes to the next run
	SELECT
		coalesce(max(change_id), 0)
	INTO
		to_ver
	FROM
		customer_change;

	WITH changed_customer AS (
		SELECT DISTINCT
			customer_id
		FROM
			customer_change
		WHERE
			change_id > coalesce(p_since, 0)
			AND change_id <= to_ver
			AND source != 'sync'
	)

	-- one row per changed customer, current values, D if it's gone
	SELECT
		jsonb_agg(jsonb_build_object(
			'op',				CASE WHEN customer.customer_id IS NULL THEN 'D' ELSE 'U' END
		  , 'CustomerID',		changed_customer.customer_id
		  , 'CustomerName',		customer.customer_name
		  , 'PhoneNumber',		customer.phone_number
		  , 'WebsiteURL',		customer.website_url
		  , 'AddressLine1',		customer.address_line1
		  , 'AddressLine2',		customer.address_line2
		  , 'PostalCode',		customer.postal_code
		  , 'CreditLimit',		customer.credit_limit
		  , 'IsOnCreditHold',	customer.is_on_credit_hold
		  , 'PaymentDays',		customer.payment_days
		  , 'HoldShared',		open_conflict.customer_id IS NOT NULL
		))
	INTO
		changes
	FROM
		changed_customer
	LEFT JOIN customer
		ON customer.customer_id = changed_customer.customer_id
	-- open conflict: CRM keeps its address until someone resolves it
	LEFT JOIN sync_conflict AS open_conflict
		ON open_conflict.customer_id = changed_customer.customer_id
		AND open_conflict.resolved_at IS NULL;

END
$$;