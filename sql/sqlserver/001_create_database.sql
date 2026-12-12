-- CRM side of the sync
IF DB_ID(N'SyncCrm') IS NULL
	CREATE DATABASE [SyncCrm]
GO