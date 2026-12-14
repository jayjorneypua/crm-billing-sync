USE SyncCrm
GO

IF OBJECT_ID(N'sync.ResendCustomer') IS NOT NULL BEGIN
	DROP PROCEDURE sync.ResendCustomer
END
GO

-- CRM won a conflict: touch the row so change tracking sends CRM's version again
CREATE PROCEDURE sync.ResendCustomer
	@CustomerID		int
AS BEGIN
	SET NOCOUNT ON

	UPDATE dbo.Customer
	SET
		AddressLine1	= AddressLine1
	  , AddressLine2	= AddressLine2
	  , PostalCode		= PostalCode
	WHERE
		CustomerID = @CustomerID

	IF @@ROWCOUNT = 0 BEGIN
		THROW 50002, N'Customer not found in CRM.', 1
	END
END
GO