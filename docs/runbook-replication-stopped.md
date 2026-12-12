# Runbook: "Replication stopped" alert (MySQL)

1. **Read the error, don't skip it.** `SHOW REPLICA STATUS\G`, then `performance_schema.replication_applier_status_by_worker`.
2. **IO thread down:** network, TLS, credentials, or the source purged the binlogs you need (then rebuild the replica).
3. **SQL thread down, 1062 or 1032:** the replica's data differs. Find out why:
   `SELECT GTID_SUBTRACT(<replica gtid_executed>, <primary gtid_executed>);` Anything returned was written directly on the replica.
4. **Compare the row** on both sides. The primary is the truth unless proven otherwise.
5. **Repair** on the replica with `sql_log_bin=0`, then `START REPLICA`.
6. **Neutralise the errant GTID:** commit an empty transaction with that GTID on the primary. Otherwise it can replay, or break replication, at the next failover.
7. **Prove it:** checksums match, subtraction is empty, `super_read_only` is ON.
8. **Review:** who could write to a replica, and why?

Never use `sql_replica_skip_counter` or "skip and hope": it hides the difference and leaves the data wrong.
