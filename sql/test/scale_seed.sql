USE SyncCrm
GO

-- scale test only, not part of the 001-008 run order
-- adds 1M customers with IDs 1000001 to 2000000, skips if already there
DECLARE @ScaleRowCount int

SELECT
	@ScaleRowCount = COUNT(*)
FROM
	dbo.Customer
WHERE
	CustomerID > 1000000

IF @ScaleRowCount = 0 BEGIN
	;WITH SeedNumber AS (
		SELECT
			value AS Number
		FROM
			GENERATE_SERIES(1, 1000000)
	)
	INSERT INTO
		dbo.Customer (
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
		1000000 + SeedNumber.Number
		, CONCAT(CHOOSE(SeedNumber.Number % 8 + 1, N'Tailspin', N'Wingtip', N'Northwind', N'Contoso', N'Fabrikam', N'Adventure', N'Litware', N'Proseware'), N' Toys (Store ', SeedNumber.Number, N')')
		, CONCAT(N'(', 200 + SeedNumber.Number % 800, N') 555-', RIGHT(CONCAT(N'000', SeedNumber.Number % 10000), 4))
		, CONCAT(N'http://www.store', SeedNumber.Number, N'.com')
		, CONCAT(N'Shop ', SeedNumber.Number % 500 + 1)
		, CASE WHEN SeedNumber.Number % 4 = 0 THEN NULL ELSE CONCAT(SeedNumber.Number % 9000 + 100, N' ', CHOOSE(SeedNumber.Number % 5 + 1, N'Main', N'Oak', N'Pine', N'Lake', N'Hill'), N' Street') END
		, RIGHT(CONCAT(N'0000', SeedNumber.Number % 99999 + 1), 5)
		, CASE WHEN SeedNumber.Number % 3 = 0 THEN NULL ELSE CAST((SeedNumber.Number % 50 + 1) * 100 AS decimal(18,2)) END
		, CASE WHEN SeedNumber.Number % 50 = 0 THEN 1 ELSE 0 END
		, CHOOSE(SeedNumber.Number % 3 + 1, 7, 14, 30)
	FROM
		SeedNumber
END
GO