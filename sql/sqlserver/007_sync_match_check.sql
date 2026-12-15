USE SyncCrm
GO

IF OBJECT_ID(N'sync.GetIdRange') IS NOT NULL BEGIN
	DROP PROCEDURE sync.GetIdRange
END
GO

-- lowest and highest customer ID, so the check can start with 10 segments
CREATE PROCEDURE sync.GetIdRange
AS BEGIN
	SET NOCOUNT ON

	SELECT
		MIN(Customer.CustomerID) AS MinID
	  , MAX(Customer.CustomerID) AS MaxID
	FROM
		dbo.Customer AS Customer
END
GO

IF OBJECT_ID(N'sync.GetCheckRows') IS NOT NULL BEGIN
	DROP PROCEDURE sync.GetCheckRows
END
GO

IF OBJECT_ID(N'sync.CheckSegment') IS NOT NULL BEGIN
	DROP PROCEDURE sync.CheckSegment
END
GO

IF OBJECT_ID(N'sync.CustomerCheckRow') IS NOT NULL BEGIN
	DROP VIEW sync.CustomerCheckRow
END
GO

-- shared fields as the agreed text both sides build the same way
-- decimals with 2 places, bit as 0/1, NULL as \N, hashed as UTF-8 like Postgres
CREATE VIEW sync.CustomerCheckRow
AS
WITH CheckText AS (
	SELECT
		Customer.CustomerID
	  , Customer.CustomerName
	  , Customer.PhoneNumber
	  , Customer.WebsiteURL
	  , Customer.AddressLine1
	  , COALESCE(Customer.AddressLine2, N'\N') AS AddressLine2
	  , Customer.PostalCode
	  , COALESCE(CAST(Customer.CreditLimit AS nvarchar(40)), N'\N') AS CreditLimit
	  , CAST(Customer.IsOnCreditHold AS nchar(1)) AS IsOnCreditHold
	  , CAST(Customer.PaymentDays AS nvarchar(11)) AS PaymentDays
	FROM
		dbo.Customer
)
SELECT
	CheckText.CustomerID
  , CheckText.CustomerName
  , CheckText.PhoneNumber
  , CheckText.WebsiteURL
  , CheckText.AddressLine1
  , CheckText.AddressLine2
  , CheckText.PostalCode
  , CheckText.CreditLimit
  , CheckText.IsOnCreditHold
  , CheckText.PaymentDays
  , HASHBYTES(
		'SHA2_256'
	  , CAST(
			CONCAT_WS(
				N'|'
			  , CheckText.CustomerID
			  , CheckText.CustomerName
			  , CheckText.PhoneNumber
			  , CheckText.WebsiteURL
			  , CheckText.AddressLine1
			  , CheckText.AddressLine2
			  , CheckText.PostalCode
			  , CheckText.CreditLimit
			  , CheckText.IsOnCreditHold
			  , CheckText.PaymentDays
			) COLLATE Latin1_General_100_CI_AS_SC_UTF8 AS varchar(max)
		)
	) AS RowHash
FROM
	CheckText
GO

-- one fingerprint for a range of IDs: row count, min, max, checksum
CREATE PROCEDURE sync.CheckSegment
	@FromID		bigint
  , @ToID		bigint
AS BEGIN
	SET NOCOUNT ON

	;WITH SegmentRow AS (
		SELECT
			COUNT(*) AS RowTotal
		  , MIN(CustomerCheckRow.CustomerID) AS MinID
		  , MAX(CustomerCheckRow.CustomerID) AS MaxID
		  , HASHBYTES(
				'SHA2_256'
			  , STRING_AGG(CAST(LOWER(CONVERT(char(64), CustomerCheckRow.RowHash, 2)) AS varchar(max)), '')
					WITHIN GROUP (ORDER BY CustomerCheckRow.CustomerID)
			) AS SegmentHash
		FROM
			sync.CustomerCheckRow
		WHERE
			CustomerCheckRow.CustomerID >= @FromID
			AND CustomerCheckRow.CustomerID < @ToID
	)
	SELECT
		SegmentRow.RowTotal
	  , SegmentRow.MinID
	  , SegmentRow.MaxID
	  , LOWER(CONVERT(varchar(64), SegmentRow.SegmentHash, 2)) AS Checksum
	FROM
		SegmentRow
END
GO

-- the rows of a small range, for the field by field compare
CREATE PROCEDURE sync.GetCheckRows
	@FromID	bigint
  , @ToID	bigint
AS BEGIN
	SET NOCOUNT ON

	SELECT
		CustomerCheckRow.CustomerID
	  , CustomerCheckRow.CustomerName
	  , CustomerCheckRow.PhoneNumber
	  , CustomerCheckRow.WebsiteURL
	  , CustomerCheckRow.AddressLine1
	  , CustomerCheckRow.AddressLine2
	  , CustomerCheckRow.PostalCode
	  , CustomerCheckRow.CreditLimit
	  , CustomerCheckRow.IsOnCreditHold
	  , CustomerCheckRow.PaymentDays
	FROM
		sync.CustomerCheckRow
	WHERE
		CustomerCheckRow.CustomerID >= @FromID
		AND CustomerCheckRow.CustomerID < @ToID
	ORDER BY
		CustomerCheckRow.CustomerID
END	
GO