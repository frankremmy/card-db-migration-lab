-- Settlement side of the card business. Synthetic and deterministic. Money is DECIMAL, never FLOAT.
CREATE DATABASE settlement;
GO
ALTER DATABASE settlement SET RECOVERY FULL;          -- without this there is no point-in-time recovery
ALTER DATABASE settlement SET READ_COMMITTED_SNAPSHOT ON;
ALTER DATABASE settlement SET QUERY_STORE = ON;
GO
USE settlement;
CREATE TABLE dbo.batches (batch_id INT IDENTITY PRIMARY KEY, scheme CHAR(4) NOT NULL, business_date DATE NOT NULL);
CREATE TABLE dbo.entries (
  entry_id BIGINT IDENTITY PRIMARY KEY,
  batch_id INT NOT NULL REFERENCES dbo.batches(batch_id),
  card_token CHAR(16) NOT NULL,
  amount DECIMAL(18,2) NOT NULL,
  currency CHAR(3) NOT NULL,
  status VARCHAR(10) NOT NULL CHECK (status IN ('settled','pending','rejected')),
  request_id VARCHAR(40) NULL);
CREATE UNIQUE INDEX ux_entries_request ON dbo.entries(request_id) WHERE request_id IS NOT NULL;
GO
INSERT dbo.batches (scheme, business_date) SELECT CASE value%2 WHEN 0 THEN 'VISA' ELSE 'MCRD' END, DATEADD(DAY, value/2, '2026-01-01') FROM GENERATE_SERIES(0, 599);
INSERT dbo.entries (batch_id, card_token, amount, currency, status)
SELECT 1 + (CAST(value AS BIGINT)*7919)%600, 'tok' + RIGHT('0000000000000' + CAST((CAST(value AS BIGINT)*104729)%50000 AS VARCHAR(13)),13),
       1 + ((value*31)%50000)/100.0, CHOOSE(1+value%3,'EUR','USD','SGD'), CHOOSE(1+value%10,'settled','settled','settled','settled','settled','settled','settled','settled','pending','rejected')
FROM GENERATE_SERIES(1, 300000);
GO
