# Runbook: MySQL cutover by GTID replication

**Owner:** DBA on duty. **Expected write freeze:** under 1 s in the lab; agree a window for production. **Rollback:** any time, same steps reversed.

## Before the window (go / no-go)
| Check | How | Go if |
|---|---|---|
| Every table has a primary key and is InnoDB | assessment in `20-mysql-migrate.sh` | 0 exceptions |
| Version, character set, SQL mode | compare both sides | same, or difference signed off |
| Replica healthy | `SHOW REPLICA STATUS\G` | both threads Yes, no error, lag near 0 |
| No errant GTIDs | `GTID_SUBTRACT(replica, primary)` | empty |
| Accounts on the target | log in as each | works, least privilege |
| Last night's restore test | Rundeck | succeeded |
| Rollback rehearsed | this runbook, reversed | done on a copy |

## Cutover
1. Announce the start. Pause scheduled jobs that write.
2. Old primary: `SET PERSIST super_read_only = ON;`
3. Note its `@@gtid_executed`. Target: `SELECT WAIT_FOR_EXECUTED_GTID_SET('<set>', 30);` must return 0.
4. Compare checksums. On large tables use pt-table-checksum beforehand instead of checksumming inside the window.
5. Target: `STOP REPLICA; RESET REPLICA ALL;` then `SET PERSIST super_read_only = OFF; SET PERSIST read_only = OFF;`
6. Point the app at the target. Watch errors, latency and write rate.
7. Make the old server replicate from the new one. This is what keeps rollback open.

**If step 3 or 4 fails:** set the old primary writable again and stop. Nothing has moved.

## Rollback
The same steps with the servers swapped. Decide on numbers agreed beforehand, such as error rate or p95 latency, not on feel.

## Afterwards
Backup from the new side, restore test, confirm monitoring, keep the old server following for the agreed period, then decommission and record the evidence.
