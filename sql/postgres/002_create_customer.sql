DO $$ BEGIN RAISE NOTICE 'dropping table customer'; END $$;
DROP TABLE IF EXISTS customer;

DO $$ BEGIN RAISE NOTICE 'creating table customer'; END $$;
CREATE TABLE customer (
	customer_id			integer			NOT NULL PRIMARY KEY
  , customer_name		varchar(100)	NOT NULL
  , phone_number		varchar(20)		NOT NULL
  , website_url			varchar(256)	NOT NULL
  , address_line1		varchar(60)		NOT NULL
  , address_line2		varchar(60)		NULL
  , postal_code			varchar(10)		NOT NULL
  , credit_limit		numeric(18,2)	NULL
  , is_on_credit_hold	boolean			NOT NULL
  , payment_days		integer			NOT NULL
  , row_ver				bigint			NOT NULL DEFAULT 1
);

DO $$ BEGIN RAISE NOTICE 'done creating table customer'; END $$