# Card database migration lab

Moving a synthetic card-issuing estate from "on-prem" to a "cloud" target on **MySQL 8.4, SQL Server 2022 and MongoDB 8.0**, with backup, point-in-time recovery, failover, rollback, monitoring and scheduled restore tests. Everything runs in Docker on one laptop, and every result below was produced by a script in this repository. The raw output is in [`evidence/`](evidence).

**What this is not.** The "cloud" side is a second set of containers, not AWS. Nothing here has carried production traffic. The data is generated: no real people, no card numbers, no CVVs.

## Results

| Drill | MySQL 8.4 | SQL Server 2022 | MongoDB 8.0 |
|---|---|---|---|
| Migration method | GTID replication | Log shipping (full + log backups + tail) | Replica set extended into the target |
| Cutover, rollback, cutover again | Yes, app writing throughout | Yes, app writing throughout | Yes, app writing throughout |
| Acknowledged writes lost | 0 of 1,334 | 0 of 182 | 0 of 2,409 |
| Longest write gap | 0.61 s | 2.7 s | 0.07 s |
| Validation before reopening | Table checksums | Row count, sum, checksum | Majority commits, then `dbHash` |
| Bad statement undone | `UPDATE` with no `WHERE` | `UPDATE` with no `WHERE` | `deleteMany` on 33,334 + 1,000 documents |
| Recovery method | Dump + replay binlogs by GTID | Full + log, `STOPAT` | Dump + oplog replay |
| Measured recovery | 19.0 s incl. starting a server | 2.3 s | 3.8 s |

Other checks:
- **MongoDB primary killed with `kill -9`:** a new primary took over, 0 of 1,142 acknowledged writes lost, writes paused 11.1 s (the default election timeout is 10 s).
- **SQL Server encrypted with TDE:** the restore fails with error 33111 until the certificate is imported. That is rehearsed on purpose.
- **Query tuning:** MySQL 113 ms to 0.15 ms with a composite index built online; SQL Server 2,767 to 3 logical reads; MongoDB 200,000 to 3 documents examined.
- **Least privilege:** the app account is refused a `DELETE` on all three engines.
- **Incident drill:** a rogue write to the MySQL replica stopped replication. The PMM alert fired 89 s later; the errant GTID was found, the row repaired and checksums matched again.

## Run it

Needs Docker with about 8 GB of memory. SQL Server has no ARM image: on Apple Silicon, Docker Desktop must use the Apple Virtualization framework with Rosetta on, because SQL Server crashes under QEMU. `ACCEPT_EULA=Y` in the compose file accepts Microsoft's licence; Developer edition is for development and test only.

```bash
scripts/00-init-env.sh       # random passwords into .env (git-ignored)
scripts/10-mysql-setup.sh    # then 11 tuning, 12 recovery, 20 migration
scripts/30-mongo-setup.sh    # then 31 failover, 32 recovery, 40 migration
scripts/50-mssql-setup.sh    # then 51 recovery, 60 migration
scripts/70-monitoring.sh     # PMM and alert rules (needs 20 done)
scripts/71-rundeck.sh        # scheduled backup, restore test, replication check
scripts/72-incident.sh       # break it on purpose, detect, repair
scripts/99-teardown.sh       # removes only this lab
```

PMM is at https://localhost:8443 and Rundeck at http://localhost:4440 (user `admin`, passwords in `.env`). Every port binds to 127.0.0.1.

## Design choices

- **A cutover is freeze, drain, compare, promote, repoint.** Writes reopen on the old side if the drain or the comparison fails.
- **Rollback is the same function run backwards.** The old server follows the new one, so going back loses nothing.
- **The app keeps a log of what the database acknowledged.** That log, not a row count, is the proof that nothing was lost.
- **Every payment carries an idempotency key** under a unique constraint, so a retry after a lost reply can't book it twice.
- **Rundeck holds no database passwords.** It asks an allow-listed runner for a job by name.
- **Backups come off the replica and are restored every night** into a scratch server, with checksum, age, count and foreign-key checks.

## Things that went wrong, and what changed

1. `SET GLOBAL super_read_only` is lost on restart, so the old primary came back writable. Now `SET PERSIST`.
2. MySQL refuses a column-level grant until the table exists, so data loads before accounts, and accounts are created outside the binary log.
3. The first migration run showed 554 duplicates. They came from an aborted run reusing IDs, but a lost reply could do the same for real, so the idempotency key was added.
4. `sqlcmd` defaults to `QUOTED_IDENTIFIER OFF`, which a filtered index rejects. All calls now use `-I`.
5. `STOPAT` accepts milliseconds, not the seven decimals of `SYSDATETIME()`.

## Limits

- One machine, small data (65 MB in MySQL). Timings show the method works, not how production would perform.
- A managed target changes the method: Amazon RDS has no `SUPER`, and Atlas can't join your own replica set. Use AWS DMS or RDS external replication, RDS native backup/restore for SQL Server, and Atlas live migration.
- PMM watches MySQL only here, and alerts are raised but not sent anywhere.
- Backups stay on the same disk. Production needs a copy off-site that can't be altered.
