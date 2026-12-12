-- Deterministic: the same rows every run, so counts and checksums can be compared.
USE issuing;
SET SESSION cte_max_recursion_depth = 600000;
INSERT INTO cardholders (external_ref, country, created_at)
WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i < 20000)
SELECT CONCAT('CH', LPAD(i,10,'0')), ELT(1+CRC32(i)%5,'MT','SE','DE','SG','GB'),
       '2024-01-01' + INTERVAL (CRC32(CONCAT('c',i)) % 600) DAY FROM n;
INSERT INTO cards (cardholder_id, token, last4, status)
WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i < 50000)
SELECT 1+CRC32(CONCAT('h',i))%20000, MD5(CONCAT('card',i)), LPAD(CRC32(CONCAT('l',i))%10000,4,'0'),
       ELT(1+CRC32(CONCAT('s',i))%10,'active','active','active','active','active','active','active','active','blocked','expired') FROM n;
INSERT INTO authorisations (card_id, amount_minor, currency, response_code, merchant_ref, authorised_at)
WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i < 500000)
SELECT 1+CRC32(CONCAT('k',i))%50000, 100+CRC32(CONCAT('a',i))%50000, ELT(1+CRC32(CONCAT('u',i))%3,'EUR','USD','SGD'),
       ELT(1+CRC32(CONCAT('r',i))%10,'00','00','00','00','00','00','00','00','05','51'),
       CONCAT('M', LPAD(CRC32(CONCAT('m',i))%8000,6,'0')),
       '2026-01-01' + INTERVAL i*50 SECOND FROM n;
ANALYZE TABLE cardholders, cards, authorisations;
