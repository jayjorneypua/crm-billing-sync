# crm-billing-sync

![ci](https://github.com/jayjorneypua/crm-billing-sync/actions/workflows/ci.yml/badge.svg)

Two-way, near-real-time sync of customers between a CRM on **SQL Server 2025** and a billing system on **PostgreSQL 18**, with conflict detection, a cross-database match check, and a 1M-row scale test.
Built by Jay Jorney Pua with Claude (Anthropic): design, code and testing done together.

## Why

Azure SQL Data Sync retires on **September 30, 2027**, with no managed replacement for two-way sync. Teams that sync SQL Server with other databases will need to build or buy something. This project builds it, the way I would run it in production: logic in the databases, a thin C# pipe in between, and checks that prove both sides match.

## Stack

| Part | Tech |
|---|---|
| CRM | SQL Server 2025, Change Tracking, T-SQL procs |
| Billing | PostgreSQL 18, trigger-based change log, PL/pgSQL functions |
| Pipe | C# / .NET 10 console apps, plain ADO.NET (Microsoft.Data.SqlClient, Npgsql), no ORM |
| CI | GitHub Actions: SQL Server + Postgres containers, every script, end-to-end tests |
| Data | WideWorldImporters `Sales.Customers` (663 rows), plus 1M generated rows for the scale test |

## How it works

```
 SQL Server (CRM)                          Postgres (billing)
 dbo.Customer                              customer
   | Change Tracking                         | triggers -> customer_change log
   v                                         v
 sync.GetCustomerChanges  --JSON pages-->  apply_customers        (crm_to_billing)
 sync.ApplyCustomers      <--JSON------    get_customer_changes   (billing_to_crm)
                     \                    /
                      SyncApp (C#, runs once, exits)
```

- **Logic lives in the databases.** Each side has a "get changes" and an "apply changes" routine. SyncApp only carries JSON between them.
- **Watermarks.** Each direction remembers where it stopped. The watermark moves in the same transaction as the writes, so a crash never skips or half-applies a batch.
- **Echo control.** Sync writes are tagged (`CHANGE_TRACKING_CONTEXT('sync')` on SQL Server, `app.source = 'sync'` on Postgres) and the "get changes" side skips them, so a change never bounces back.
- **History loss.** Change Tracking keeps 7 days. If the watermark is older than that, the proc throws 50001 and SyncApp falls back to a full load.

### Field ownership

| Owner | Fields |
|---|---|
| CRM | CustomerName, PhoneNumber, WebsiteURL |
| Billing | CreditLimit, IsOnCreditHold, PaymentDays |
| Shared (both can edit) | AddressLine1, AddressLine2, PostalCode |

Each side only writes the fields it is allowed to take from the other side. Customers are created in CRM. Billing never creates them; CRM only inserts a row from billing when a conflict is resolved in billing's favor.

## Conflicts

A conflict can only happen on a field both sides can write, or on a delete.

- **address:** both sides' users changed the address (line 1, line 2, postal code, treated as one unit) since the last sync, and the values differ. It is logged to `sync_conflict`. Each side keeps its own address until someone resolves it, and every other field keeps syncing.
- **delete_vs_edit:** one side deleted the customer while the other edited it. It is logged, and the customer is held in both directions (no delete, no re-create) until resolved.
- **Resolve:** `resolve_conflict(conflict_id, 'crm' | 'billing')`. If billing wins, its version is resent to CRM. If CRM wins, `sync.ResendCustomer` resends CRM's version.

## Match check (MatchCheck)

The sync can't see changes it was never told about: a manual fix, a bad restore, a bug. MatchCheck proves both sides hold the same data, without copying either table across the network.

- **Same text on both sides:** each row becomes one agreed string (shared fields joined with `|`, decimals with 2 places, booleans as 0/1, NULL as `\N`), hashed with SHA-256 over UTF-8. The tables don't need the same names or types. Only this text has to match.
- **Segments:** each database checksums a range of IDs and returns one short fingerprint. MatchCheck starts with 10 segments and asks both databases at the same time. A segment that differs is split into 10 and checked again. At 1,000 IDs or fewer, the rows are pulled and compared field by field.
- **Report:** missing in billing, missing in CRM, or `different: <fields>`. Customers with an open conflict print as "held by conflict", not as mismatches. Any mismatch exits with code 1, so a scheduler or CI can alert on it.

## Scale test: 1M customers (laptop, SQL Server 2025 + Postgres 18)

| Test | Result |
|---|---|
| Full sync of 1M new CRM customers | **49.9 s** |
| Echo check (next run) | 0 rows, 1.0 s |
| 10k CRM phone edits | 1.9 s |
| Match check at 1M rows | 29.1 s -> **15.7 s** after tuning |
| 5 rows of silent drift planted in billing | all 5 found, exit code 1 |
| Healing the drift (resend + sync + match check) | 0 mismatches |

What broke on the way, and the fixes:
- **One 1M-row batch crashed.** Postgres jsonb has a hard limit of 268,435,455 bytes. Fix: page the sync at 50,000 rows by customer ID, with all pages in one Postgres transaction so a crash halfway leaves the watermark where it was.
- **Paging timed out at first.** Each page re-read all 1M changes from Change Tracking. Fix: read the change table once per run into `sync.PendingCustomerChange`, then page by ID with index seeks.
- **Match check tuning:** starting at 10 segments (instead of one whole-table pass) and hashing both databases in parallel halved the time.

Next optimization: store each row's hash when the row is written, so the match check reads hashes instead of computing 1M of them on every run.

## Repo layout

```
sql/
  sqlserver/   001-007  database, table, Change Tracking, sync procs, resend, match check
  postgres/    001-008  database, table, change log, sync functions, conflicts, resolve, match check
  test/        scale_seed.sql (1M customers, not part of the run order)
src/
  SyncApp/     the sync, both directions
  Simulator/   random edits on both sides, plus planned conflicts
  MatchCheck/  cross-database diff
.github/workflows/ci.yml
```

## Setup

1. Install Visual Studio, SQL Server 2025 Developer, SSMS, PostgreSQL 18 + pgAdmin.
2. Restore `WideWorldImporters-Full.bak` from the Microsoft sql-server-samples releases.
3. Clone this repo.
4. SSMS: run `sql/sqlserver` 001-007 in order.
5. pgAdmin: run `sql/postgres/001` on the `postgres` database, then 002-008 on `billing`.
6. Set the `PGPASSWORD` environment variable. SQL Server uses Windows login locally. To use a SQL login (as CI does), set `CRM_CONNECTION_STRING`.
7. Run SyncApp. The first run is a full load.

## CI

Every push spins up SQL Server 2025 and Postgres 18 in containers, restores WideWorldImporters, runs every script in order, builds the solution, then checks:
1. The first sync loads all 663 customers.
2. The second sync moves 0 rows (no echo).
3. The match check is clean.
4. A planted drift makes the match check fail, which proves the alarm actually fires.

## Known limits

- One SyncApp at a time (the parked change table is shared).
- Change Tracking keeps 7 days. A longer outage means a full load.
- Scale numbers are from one laptop with both databases local, not separate servers.