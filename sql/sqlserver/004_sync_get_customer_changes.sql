USE SyncCrm
GO

IF SCHEMA_ID(N'sync') IS NULL BEGIN
	PRINT N'creating schema sync'
	EXEC (N'CREATE SCHEMA sync')
	PRINT N'done creating schema sync'
END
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
	@Since		bigint = NULL	-- NULL = full load
  , @To			bigint OUTPUT
  , @Changes	nvarchar(max) OUTPUT
AS BEGIN
	SET NOCOUNT ON

	-- take the watermark first, anything newer goes to the next run
	SET @To = CHANGE_TRACKING_CURRENT_VERSION()

	IF @Since IS NULL BEGIN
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
			FOR JSON PATH, INCLUDE_NULL_VALUES
		)
		RETURN
	END

	IF @Since < CHANGE_TRACKING_MIN_VALID_VERSION(OBJECT_ID(N'dbo.Customer')) BEGIN
		THROW 50001, N'Change history was cleaned up. Run a full load.', 1
	END

	SET @Changes = (
		SELECT
			CustomerChange.SYS_CHANGE_OPERATION AS op
		  , CustomerChange.CustomerID
		  , Customer.CustomerName
		  , Customer.PhoneNumber
		  , Customer.WebsiteURL
		  , Customer.AddressLine1
		  , Customer.AddressLine2
		  , Customer.PostalCode
		  , Customer.CreditLimit
		  , Customer.IsOnCreditHold
		  , Customer.PaymentDays
		  -- NULL = insert or every column changed, count it as touched
		  , CAST(CASE
				WHEN CustomerChange.SYS_CHANGE_COLUMNS IS NULL THEN 1
				WHEN CHANGE_TRACKING_IS_COLUMN_IN_MASK(COLUMNPROPERTY(OBJECT_ID(N'dbo.Customer'), N'AddressLine1', 'ColumnId'), CustomerChange.SYS_CHANGE_COLUMNS) = 1 THEN 1
				WHEN CHANGE_TRACKING_IS_COLUMN_IN_MASK(COLUMNPROPERTY(OBJECT_ID(N'dbo.Customer'), N'AddressLine2', 'ColumnId'), CustomerChange.SYS_CHANGE_COLUMNS) = 1 THEN 1
				WHEN CHANGE_TRACKING_IS_COLUMN_IN_MASK(COLUMNPROPERTY(OBJECT_ID(N'dbo.Customer'), N'PostalCode', 'ColumnId'), CustomerChange.SYS_CHANGE_COLUMNS) = 1 THEN 1
				ELSE 0
			END AS bit) AS SharedChanged
		FROM
			CHANGETABLE(CHANGES dbo.Customer, @Since) AS CustomerChange
		LEFT JOIN dbo.Customer AS Customer
			ON Customer.CustomerID = CustomerChange.CustomerID
		WHERE
			CustomerChange.SYS_CHANGE_VERSION <= @To
			AND (
				CustomerChange.SYS_CHANGE_CONTEXT IS NULL
				OR CustomerChange.SYS_CHANGE_CONTEXT != CAST('sync' AS varbinary(128))
			)
		FOR JSON PATH, INCLUDE_NULL_VALUES
	)
END
GO

PRINT N'done creating sync.GetCustomerChanges'
GO