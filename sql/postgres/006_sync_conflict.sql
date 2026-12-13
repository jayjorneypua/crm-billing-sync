DROP TABLE IF EXISTS sync_conflict;

-- changes the sync can't merge on its own
CREATE TABLE sync_conflict (
	conflict_id				bigint			GENERATED ALWAYS AS IDENTITY PRIMARY KEY
  , customer_id				integer			NOT NULL
  , conflict_type			text			NOT NULL	-- address, delete_vs_edit
  , crm_address_line1		varchar(60)		NULL
  , crm_address_line2		varchar(60)		NULL
  , crm_postal_code			varchar(10)		NULL
  , billing_address_line1	varchar(60)		NULL
  , billing_address_line2	varchar(60)		NULL
  , billing_postal_code		varchar(10)		NULL
  , detected_at				timestamptz		NOT NULL DEFAULT now()
  , resolved_at				timestamptz		NULL
);

-- one open conflict per customer per type
CREATE UNIQUE INDEX ux_sync_conflict_open
ON sync_conflict (customer_id, conflict_type)
WHERE resolved_at IS NULL;