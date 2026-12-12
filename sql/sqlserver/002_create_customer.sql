USE SyncCrm
GO

IF OBJECT_ID(N'dbo.Customer') IS NULL
CREATE TABLE dbo.Customer (
	CustomerID       int            NOT NULL PRIMARY KEY
  , CustomerName     nvarchar(100)  NOT NULL
  , PhoneNumber      nvarchar(20)   NOT NULL
  , WebsiteURL       nvarchar(256)  NOT NULL
  , AddressLine1     nvarchar(60)   NOT NULL
  , AddressLine2     nvarchar(60)   NULL
  , PostalCode       nvarchar(10)   NOT NULL
  , CreditLimit      decimal(18,2)  NULL
  , IsOnCreditHold   bit            NOT NULL
  , PaymentDays      int            NOT NULL
  , RowVer           rowversion
)
GO

-- seed from WideWorldImporters, only when the table is empty
IF NOT EXISTS (SELECT 1 FROM dbo.Customer)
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
	c.CustomerID
  , c.CustomerName
  , c.PhoneNumber
  , c.WebsiteURL
  , c.DeliveryAddressLine1
  , c.DeliveryAddressLine2
  , c.DeliveryPostalCode
  , c.CreditLimit
  , c.IsOnCreditHold
  , c.PaymentDays
FROM
	WideWorldImporters.Sales.Customers AS c
GO
