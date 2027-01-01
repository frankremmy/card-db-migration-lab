# SQL Server practice, by hand

The main lab runs from scripts. Here I run the SQL Server steps one at a time at the SQL prompt. Same made-up settlement data, on two separate practice servers in Docker: `old` and `new`.

| # | Stage | Status |
|---|---|---|
| 1 | Set up the database and limit what the app can do | Done, 1 January 2027 |
| 2 | Make a slow search fast | Done, 1 January 2027 |
| 3 | Undo a bad update by restoring to a point in time | Done, 1 January 2027 |
| 4 | Encrypt the database, then restore it without its certificate | Done, 1 January 2027 |
| 5 | Move to the new server, and back | Next |

## Stage 1: set up and permissions

- 300,000 settlement entries in 600 batches, in the `FULL` recovery model, which point-in-time recovery needs.
- The `app` account has `SELECT` and `INSERT` on the entries table. It could read, and its `DELETE` was refused with error 229. Output: [`evidence/1-permissions.txt`](evidence/1-permissions.txt).
- **What went wrong:** the first app login failed. The server's error log showed error 18456, state 5: the login didn't exist yet. Creating it fixed the problem.

## Stage 2: make a slow search fast

Finding one card's settled payments took 2,767 logical reads, because SQL Server had to read the whole table. After adding an index on `(card_token, status)` that also holds `amount`, the same search took 3. Both runs found the same 6 payments, worth 2,373.30. Output: [`evidence/2-index.txt`](evidence/2-index.txt).

## Stage 3: undo a bad update

I took a full backup, added 1,000 payments, then ran an `UPDATE` with no `WHERE`. All 301,000 entries became `rejected`.

To recover, I backed up the log, restored the full backup to a separate copy, and replayed the log with `STOPAT` set to a time before the accident. Then I repaired the live table from the copy. 271,000 rows needed fixing, and the counts matched the ones from before, including the 1,000 payments that weren't in the full backup. Output: [`evidence/3-point-in-time.txt`](evidence/3-point-in-time.txt).

## Stage 4: encryption and the missing certificate

I encrypted the database with TDE (AES-256) and tried to restore its backup on the new server. It failed with error 33111, because that server didn't have the certificate. After I imported the certificate and its private key, the same backup restored. Output: [`evidence/4-encryption.txt`](evidence/4-encryption.txt).

Here the certificate backup sits in the same folder as the database backup, which is fine for practice only. In production it belongs somewhere separate with its own access control, so that one stolen folder isn't enough to read the data.

## Run it

Needs the main lab's `.env` (`scripts/00-init-env.sh` creates it).

```bash
docker compose --env-file ../.env up -d old
./sql old < ../mssql/01-schema-seed.sql
./sql old        # administrator prompt
./sql old app    # the app's prompt, once its login exists
```
