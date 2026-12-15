USE SyncCrm
GO

IF SCHEMA_ID(N'sync') IS NULL BEGIN
	PRINT N'creating schema sync'
	EXEC (N'CREATE SCHEMA sync')
	PRINT N'done creating schema sync'
END
GO

IF OBJECT_ID(N'sync.PendingCustomerChange') IS NOT NULL BEGIN
	DROP TABLE sync.PendingCustomerChange
END
GO

-- this run's CRM changes, read from change tracking once, then paged by ID
CREATE TABLE sync.PendingCustomerChange (
	CustomerID		int			NOT NULL PRIMARY KEY
  , Operation		nchar(1)	NOT NULL
  , SharedChanged	bit			NOT NULL
)
GO

IF OBJECT_ID(N'sync.GetCustomerChanges') IS NOT NULL BEGIN
	PRINT N'dropping sync.GetCustomerChanges'
	DROP PROCEDURE sync.GetCustomerChanges
END
GO

PRINT N'creating sync.GetCustomerChanges'
GO

-- CRM changes for billing, skips rows the sync itself wrote
CREATE PROCEDURE sync.GetCustomerChanges
	@Since				bigint = NULL	-- NULL = full load
  , @To					bigint OUTPUT	-- NULL on the first page, then pass it back
  , @Changes			nvarchar(max) OUTPUT
  , @AfterCustomerID	int = 0			-- page starts after this ID
  , @PageSize			int = 50000		-- keeps each batch far under the 256 MB jsonb cap
  , @LastCustomerID		int OUTPUT		-- NULL = no more pages
AS BEGIN
	SET NOCOUNT ON

	-- watermark on the first page only, so every page reads up to the same point
	IF @To IS NULL BEGIN
		SET @To = CHANGE_TRACKING_CURRENT_VERSION()
	END

	IF @Since IS NULL BEGIN
		;WITH PageCustomer AS (
			SELECT TOP (@PageSize)
				Customer.CustomerID
			FROM
				dbo.Customer AS Customer
			WHERE
				Customer.CustomerID > @AfterCustomerID
			ORDER BY
				Customer.CustomerID
		)
		SELECT
			@LastCustomerID = MAX(PageCustomer.CustomerID)
		FROM
			PageCustomer

		SET @Changes = (
			SELECT
				'I' AS op
			  , Customer.CustomerID
			  , Customer.CustomerName
			  , Customer.PhoneNumber
			  , Customer.WebsiteURL
			  , Customer.AddressLine1
			  , Customer.AddressLine2
			  , Customer.PostalCode
			  , Customer.CreditLimit
			  , Customer.IsOnCreditHold
			  , Customer.PaymentDays
			FROM
				dbo.Customer AS Customer
			WHERE
				Customer.CustomerID > @AfterCustomerID
				AND Customer.CustomerID <= @LastCustomerID
			FOR JSON PATH, INCLUDE_NULL_VALUES
		)
		RETURN
	END

	IF @Since < CHANGE_TRACKING_MIN_VALID_VERSION(OBJECT_ID(N'dbo.Customer')) BEGIN
		THROW 50001, N'Change history was cleaned up. Run a full load.', 1
	END

	
	-- first page: read change tracking once and park it, later pages just seek by ID
	IF @AfterCustomerID = 0 BEGIN
		TRUNCATE TABLE sync.PendingCustomerChange

		INSERT INTO
			sync.PendingCustomerChange (
				CustomerID
			  , Operation
			  , SharedChanged
			)
		SELECT
			CustomerChange.CustomerID
		  , CustomerChange.SYS_CHANGE_OPERATION
			-- did CRM touch the address?
		  , CAST(CASE
				WHEN CustomerChange.SYS_CHANGE_COLUMNS IS NULL THEN 1
				WHEN CHANGE_TRACKING_IS_COLUMN_IN_MASK(COLUMNPROPERTY(OBJECT_ID(N'dbo.Customer'), N'AddressLine1', 'ColumnId'), CustomerChange.SYS_CHANGE_COLUMNS) = 1 THEN 1
				WHEN CHANGE_TRACKING_IS_COLUMN_IN_MASK(COLUMNPROPERTY(OBJECT_ID(N'dbo.Customer'), N'AddressLine2', 'ColumnId'), CustomerChange.SYS_CHANGE_COLUMNS) = 1 THEN 1
				WHEN CHANGE_TRACKING_IS_COLUMN_IN_MASK(COLUMNPROPERTY(OBJECT_ID(N'dbo.Customer'), N'PostalCode', 'ColumnId'), CustomerChange.SYS_CHANGE_COLUMNS) = 1 THEN 1
				ELSE 0
			END AS bit)
		FROM
			CHANGETABLE(CHANGES dbo.Customer, @Since) AS CustomerChange
		WHERE
			CustomerChange.SYS_CHANGE_VERSION <= @To
			AND (
				CustomerChange.SYS_CHANGE_CONTEXT IS NULL
				OR CustomerChange.SYS_CHANGE_CONTEXT != CAST('sync' AS varbinary(128))
			)
	END

	;WITH PageChange AS (
		SELECT TOP (@PageSize)
			PendingChange.CustomerID
		FROM
			sync.PendingCustomerChange AS PendingChange
		WHERE
			PendingChange.CustomerID > @AfterCustomerID
		ORDER BY
			PendingChange.CustomerID
	)
	SELECT
		@LastCustomerID = MAX(PageChange.CustomerID)
	FROM
		PageChange

	SET @Changes = (
		SELECT
			PendingChange.Operation AS op
		  , PendingChange.CustomerID
		  , Customer.CustomerName
		  , Customer.PhoneNumber
		  , Customer.WebsiteURL
		  , Customer.AddressLine1
		  , Customer.AddressLine2
		  , Customer.PostalCode
		  , Customer.CreditLimit
		  , Customer.IsOnCreditHold
		  , Customer.PaymentDays
		  , PendingChange.SharedChanged
		FROM
			sync.PendingCustomerChange AS PendingChange
		LEFT JOIN dbo.Customer AS Customer
			ON Customer.CustomerID = PendingChange.CustomerID
		WHERE
			PendingChange.CustomerID > @AfterCustomerID
			AND PendingChange.CustomerID <= @LastCustomerID
		FOR JSON PATH, INCLUDE_NULL_VALUES
	)
END
GO

PRINT N'done creating sync.GetCustomerChanges'
GO