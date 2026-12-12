-- Synthetic card-issuing data. No real people, no PANs, no CVVs: a card is a token plus last4.
CREATE DATABASE IF NOT EXISTS issuing CHARACTER SET utf8mb4;
USE issuing;
CREATE TABLE cardholders (
  id INT UNSIGNED PRIMARY KEY AUTO_INCREMENT,
  external_ref CHAR(12) NOT NULL UNIQUE,
  country CHAR(2) NOT NULL,
  created_at DATETIME NOT NULL
) ENGINE=InnoDB;
CREATE TABLE cards (
  id INT UNSIGNED PRIMARY KEY AUTO_INCREMENT,
  cardholder_id INT UNSIGNED NOT NULL,
  token CHAR(32) NOT NULL UNIQUE,
  last4 CHAR(4) NOT NULL,
  status ENUM('active','blocked','expired') NOT NULL,
  CONSTRAINT fk_cards_holder FOREIGN KEY (cardholder_id) REFERENCES cardholders(id)
) ENGINE=InnoDB;
CREATE TABLE authorisations (
  id BIGINT UNSIGNED PRIMARY KEY AUTO_INCREMENT,
  card_id INT UNSIGNED NOT NULL,
  amount_minor INT NOT NULL,            -- money in minor units, never FLOAT
  currency CHAR(3) NOT NULL,
  response_code CHAR(2) NOT NULL,       -- 00 approved, 05 declined, 51 insufficient funds
  merchant_ref VARCHAR(20) NOT NULL,    -- deliberately has no index; see the tuning drill
  authorised_at DATETIME(3) NOT NULL,
  request_id VARCHAR(40) NULL UNIQUE,   -- idempotency key: a retried payment cannot be booked twice
  CONSTRAINT fk_auth_card FOREIGN KEY (card_id) REFERENCES cards(id)
) ENGINE=InnoDB;
