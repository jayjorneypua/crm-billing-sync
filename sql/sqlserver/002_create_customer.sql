USE SyncCrm
GO

IF OBJECT_ID(N'dbo.Customer') IS NOT NULL BEGIN
	PRINT N'dropping dbo.Customer'
	DROP TABLE dbo.Customer
END
GO

PRINT N'creating dbo.Customer'
CREATE TABLE dbo.Customer (
	CustomerID		int				NOT NULL PRIMARY KEY
  , CustomerName	nvarchar(100)	NOT NULL
  , PhoneNumber		nvarchar(20)	NOT NULL
  , WebsiteURL		nvarchar(256)	NOT NULL
  , AddressLine1	nvarchar(60)	NOT NULL
  , AddressLine2	nvarchar(60)	NULL
  , PostalCode		nvarchar(10)	NOT NULL
  , CreditLimit		decimal(18,2)	NULL
  , IsOnCreditHold	bit				NOT NULL
  , PaymentDays		int				NOT NULL
  , RowVer			rowversion
)
PRINT N'done creating dbo.Customer'
GO

-- seed from WideWorldImporters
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
	SourceCustomer.CustomerID
  , SourceCustomer.CustomerName
  , SourceCustomer.PhoneNumber
  , SourceCustomer.WebsiteURL
  , SourceCustomer.DeliveryAddressLine1
  , SourceCustomer.DeliveryAddressLine2
  , SourceCustomer.DeliveryPostalCode
  , SourceCustomer.CreditLimit
  , SourceCustomer.IsOnCreditHold
  , SourceCustomer.PaymentDays
FROM
	WideWorldImporters.Sales.Customers AS SourceCustomer
PRINT CONCAT(N'inserted ', @@ROWCOUNT, N' rows into dbo.Customer')
GO