-- CRM side of the sync, rebuilt from zero
USE master
GO

IF DB_ID(N'SyncCrm') IS NOT NULL BEGIN
	PRINT N'dropping database SyncCrm'
	ALTER DATABASE SyncCrm SET SINGLE_USER WITH ROLLBACK IMMEDIATE
	DROP DATABASE SyncCrm
END
GO

PRINT N'creating database SyncCrm'
CREATE DATABASE SyncCrm
PRINT N'done creating database SyncCrm'
GO