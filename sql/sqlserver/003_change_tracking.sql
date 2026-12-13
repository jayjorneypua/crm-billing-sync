USE SyncCrm
GO

IF NOT EXISTS (
	SELECT
		1
	FROM
		sys.change_tracking_databases
	WHERE
		database_id = DB_ID(N'SyncCrm')
) BEGIN
	PRINT N'turning on change tracking for SyncCrm'
	ALTER DATABASE SyncCrm
	SET CHANGE_TRACKING = ON (CHANGE_RETENTION = 7 DAYS, AUTO_CLEANUP = ON)
	PRINT N'done turning on change tracking for SyncCrm'
END
GO

IF NOT EXISTS (
	SELECT
		1
	FROM
		sys.change_tracking_tables
	WHERE
		object_id = OBJECT_ID(N'dbo.Customer')
) BEGIN
	PRINT N'turning on change tracking for dbo.Customer'
	ALTER TABLE dbo.Customer
	ENABLE CHANGE_TRACKING
	WITH (TRACK_COLUMNS_UPDATED = ON)
	PRINT N'done turning on change tracking for dbo.Customer'
END
GO