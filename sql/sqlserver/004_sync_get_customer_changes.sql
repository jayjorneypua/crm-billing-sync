USE SyncCrm;
GO

IF SCHEMA_ID(N'sync') IS NULL
	EXEC (N'CREATE SCHEMA sync')
GO

CREATE OR ALTER PROCEDURE sync.GetCustomerChanges
    @Since    bigint = NULL      -- NULL = full load
  , @To       bigint OUTPUT
  , @Changes  nvarchar(max) OUTPUT

AS 
BEGIN
	SET NOCOUNT ON

    -- take the watermark first, anything newer goes to the next run
	SET @To = CHANGE_TRACKING_CURRENT_VERSION()

	IF @Since IS NULL BEGIN
		SET @Changes = (
			SELECT
                'I' AS op
              , c.CustomerID
              , c.CustomerName
              , c.PhoneNumber
              , c.WebsiteURL
              , c.AddressLine1
              , c.AddressLine2
              , c.PostalCode
              , c.CreditLimit
              , c.IsOnCreditHold
              , c.PaymentDays
            FROM 
                dbo.Customer AS c
            FOR 
                JSON PATH, INCLUDE_NULL_VALUES
		)
        RETURN
	END

    IF @Since < CHANGE_TRACKING_MIN_VALID_VERSION(OBJECT_ID(N'dbo.Customer'))
        THROW 50001, N'Change history was cleaned up. Run a full load.', 1

    SET @Changes = (
        SELECT
            ct.SYS_CHANGE_OPERATION AS op
          , ct.CustomerID
          , c.CustomerName
          , c.PhoneNumber
          , c.WebsiteURL
          , c.AddressLine1
          , c.AddressLine2
          , c.PostalCode
          , c.CreditLimit
          , c.IsOnCreditHold
          , c.PaymentDays
        FROM CHANGETABLE(CHANGES dbo.Customer, @Since) AS ct
        LEFT JOIN dbo.Customer AS c
            ON c.CustomerID = ct.CustomerID
        WHERE ct.SYS_CHANGE_VERSION <= @To
          AND (ct.SYS_CHANGE_CONTEXT IS NULL
               OR ct.SYS_CHANGE_CONTEXT <> CAST('sync' AS varbinary(128)))
        FOR JSON PATH, INCLUDE_NULL_VALUES
    )

END
GO