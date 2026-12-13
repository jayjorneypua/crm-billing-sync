-- where each sync direction stopped
CREATE TABLE IF NOT EXISTS sync_watermark
(
    direction     text         NOT NULL PRIMARY KEY
  , last_version  bigint       NOT NULL
  , updated_at    timestamptz  NOT NULL DEFAULT now()
);

-- NULL = never synced, app does a full load
CREATE OR REPLACE FUNCTION get_watermark(p_direction text)
RETURNS bigint
LANGUAGE sql STABLE AS $$
    SELECT last_version
    FROM sync_watermark
    WHERE direction = p_direction;
$$;

-- apply a CRM batch and move the watermark, all in one transaction
CREATE OR REPLACE FUNCTION apply_customers(p_changes jsonb, p_to_ver bigint)
RETURNS integer
LANGUAGE plpgsql AS $$
DECLARE
    v_rows integer;
BEGIN
    -- tag our writes so they don't echo back to SQL Server
    PERFORM set_config('app.source', 'sync', true);

    WITH src AS
    (
        SELECT *
        FROM jsonb_to_recordset(coalesce(p_changes, '[]'::jsonb)) AS j
        (
            "op"              text
          , "CustomerID"      integer
          , "CustomerName"    varchar(100)
          , "PhoneNumber"     varchar(20)
          , "WebsiteURL"      varchar(256)
          , "AddressLine1"    varchar(60)
          , "AddressLine2"    varchar(60)
          , "PostalCode"      varchar(10)
          , "CreditLimit"     numeric(18,2)
          , "IsOnCreditHold"  boolean
          , "PaymentDays"     integer
        )
    )
    , del AS
    (
        DELETE FROM customer AS c
        USING src AS s
        WHERE s."op" = 'D'
          AND c.customer_id = s."CustomerID"
        RETURNING 1
    )
    , ups AS
    (
        INSERT INTO customer
        (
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
            s."CustomerID"
          , s."CustomerName"
          , s."PhoneNumber"
          , s."WebsiteURL"
          , s."AddressLine1"
          , s."AddressLine2"
          , s."PostalCode"
          , s."CreditLimit"
          , s."IsOnCreditHold"
          , s."PaymentDays"
        FROM src AS s
        WHERE s."op" <> 'D'
        -- existing row: take only CRM-owned and shared fields, billing keeps its credit fields
        ON CONFLICT (customer_id) DO UPDATE
        SET customer_name = EXCLUDED.customer_name
          , phone_number  = EXCLUDED.phone_number
          , website_url   = EXCLUDED.website_url
          , address_line1 = EXCLUDED.address_line1
          , address_line2 = EXCLUDED.address_line2
          , postal_code   = EXCLUDED.postal_code
        -- skip writes that change nothing
        WHERE (customer.customer_name, customer.phone_number, customer.website_url
             , customer.address_line1, customer.address_line2, customer.postal_code)
              IS DISTINCT FROM
              (EXCLUDED.customer_name, EXCLUDED.phone_number, EXCLUDED.website_url
             , EXCLUDED.address_line1, EXCLUDED.address_line2, EXCLUDED.postal_code)
        RETURNING 1
    )
    SELECT (SELECT count(*) FROM del) + (SELECT count(*) FROM ups)
    INTO v_rows;

    INSERT INTO sync_watermark (direction, last_version)
    VALUES ('crm_to_billing', p_to_ver)
    ON CONFLICT (direction) DO UPDATE
    SET last_version = EXCLUDED.last_version
      , updated_at   = now();

    RETURN v_rows;
END;
$$;