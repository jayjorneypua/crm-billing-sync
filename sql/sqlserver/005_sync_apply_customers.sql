USE SyncCrm
GO

IF OBJECT_ID(N'sync.ApplyCustomers') IS NOT NULL BEGIN
	PRINT N'dropping sync.ApplyCustomers'
	DROP PROCEDURE sync.ApplyCustomers
END
GO

IF OBJECT_ID(N'sync.GetWatermark') IS NOT NULL BEGIN
	PRINT N'dropping sync.GetWatermark'
	DROP PROCEDURE sync.GetWatermark
END
GO

IF OBJECT_ID(N'sync.Watermark') IS NOT NULL BEGIN
	PRINT N'dropping sync.Watermark'
	DROP TABLE sync.Watermark
END
GO

-- where each sync direction stopped
PRINT N'creating sync.Watermark'
CREATE TABLE sync.Watermark (
	Direction		nvarchar(50)	NOT NULL PRIMARY KEY
  , LastVersion		bigint			NOT NULL
  , UpdatedAt		datetimeoffset	NOT NULL DEFAULT SYSDATETIMEOFFSET()
)
PRINT N'done creating sync.Watermark'
GO

PRINT N'creating sync.GetWatermark'
GO

-- NULL = never synced
CREATE PROCEDURE sync.GetWatermark
	@Direction		nvarchar(50)
  , @LastVersion	bigint OUTPUT
AS BEGIN
	SET NOCOUNT ON

	SELECT
		@LastVersion = LastVersion
	FROM
		sync.Watermark
	WHERE
		Direction = @Direction
END
GO

PRINT N'done creating sync.GetWatermark'
PRINT N'creating sync.ApplyCustomers'
GO

-- apply a billing batch and move the watermark together
CREATE PROCEDURE sync.ApplyCustomers
	@Changes	nvarchar(max)
  , @To			bigint
AS BEGIN
	SET NOCOUNT ON
	SET XACT_ABORT ON

	-- tag our writes so they don't echo back to billing
	DECLARE @Context varbinary(128) = CAST('sync' AS varbinary(128))

	-- parse the batch once, the three writes below reuse it
	SELECT
		*
	INTO
		#BillingChange
	FROM
		OPENJSON(@Changes) WITH (
			Op				char(1)			'$.op'
		  , CustomerID		int
		  , CustomerName	nvarchar(100)
		  , PhoneNumber		nvarchar(20)
		  , WebsiteURL		nvarchar(256)
		  , AddressLine1	nvarchar(60)
		  , AddressLine2	nvarchar(60)
		  , PostalCode		nvarchar(10)
		  , CreditLimit		decimal(18,2)
		  , IsOnCreditHold	bit
		  , PaymentDays		int
		  , HoldShared		bit
		)

	-- open conflict in billing: CRM keeps its address until someone resolves it
	UPDATE BillingChange
	SET
		AddressLine1	= Customer.AddressLine1
	  , AddressLine2	= Customer.AddressLine2
	  , PostalCode		= Customer.PostalCode
	FROM
		#BillingChange AS BillingChange
	JOIN dbo.Customer AS Customer
		ON Customer.CustomerID = BillingChange.CustomerID
	WHERE
		BillingChange.HoldShared = 1

	-- customer writes and the watermark must land together
	BEGIN TRANSACTION;

	WITH CHANGE_TRACKING_CONTEXT (@Context)
	DELETE Customer
	FROM
		dbo.Customer AS Customer
	JOIN #BillingChange AS BillingChange
		ON BillingChange.CustomerID = Customer.CustomerID
	WHERE
		BillingChange.Op = 'D';

	-- existing row: take only billing-owned and shared fields, CRM keeps its own
	WITH CHANGE_TRACKING_CONTEXT (@Context)
	UPDATE Customer
	SET
		CreditLimit		= BillingChange.CreditLimit
	  , IsOnCreditHold	= BillingChange.IsOnCreditHold
	  , PaymentDays		= BillingChange.PaymentDays
	  , AddressLine1	= BillingChange.AddressLine1
	  , AddressLine2	= BillingChange.AddressLine2
	  , PostalCode		= BillingChange.PostalCode
	FROM
		dbo.Customer AS Customer
	JOIN #BillingChange AS BillingChange
		ON BillingChange.CustomerID = Customer.CustomerID
	WHERE
		BillingChange.Op = 'U'
		-- skip writes that change nothing
		AND EXISTS (
			SELECT Customer.CreditLimit, Customer.IsOnCreditHold, Customer.PaymentDays, Customer.AddressLine1, Customer.AddressLine2, Customer.PostalCode
			EXCEPT
			SELECT BillingChange.CreditLimit, BillingChange.IsOnCreditHold, BillingChange.PaymentDays, BillingChange.AddressLine1, BillingChange.AddressLine2, BillingChange.PostalCode
		);

	-- new row from billing gets every column
	WITH CHANGE_TRACKING_CONTEXT (@Context)
	INSERT INTO dbo.Customer (
		CustomerID
	  , CustomerName
	  , PhoneNumber
	  , WebsiteURL
	  , AddressLine1
	  , AddressLine2
	  , PostalCode
	  , CreditLimit
	  , IsOnCreditHold
	  , PaymentDays
	)
	SELECT
		BillingChange.CustomerID
	  , BillingChange.CustomerName
	  , BillingChange.PhoneNumber
	  , BillingChange.WebsiteURL
	  , BillingChange.AddressLine1
	  , BillingChange.AddressLine2
	  , BillingChange.PostalCode
	  , BillingChange.CreditLimit
	  , BillingChange.IsOnCreditHold
	  , BillingChange.PaymentDays
	FROM
		#BillingChange AS BillingChange
	WHERE
		BillingChange.Op = 'U'
		AND NOT EXISTS (
			SELECT 1
			FROM dbo.Customer AS Customer
			WHERE Customer.CustomerID = BillingChange.CustomerID
		)

	UPDATE sync.Watermark
	SET
		LastVersion	= @To
	  , UpdatedAt	= SYSDATETIMEOFFSET()
	WHERE
		Direction = N'billing_to_crm'

	IF @@ROWCOUNT = 0 BEGIN
		INSERT INTO sync.Watermark (Direction, LastVersion)
		VALUES (N'billing_to_crm', @To)
	END

	COMMIT
END
GO

PRINT N'done creating sync.ApplyCustomers'
GO