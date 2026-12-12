"""A tiny card-authorisation app that never stops writing.

It reads the database address from a file (standing in for DNS or a proxy), so a cutover is just
changing that file. It logs every write the database ACKNOWLEDGED, which lets us prove afterwards
that no acknowledged write was lost. Runs inside MySQL Shell: mysqlsh --py -f writer.py
"""
import os, time
ctl, pw = "/ctl", os.environ["APP_PW"]
session, host, seq = None, None, 0
RUN = f"LIVE-{int(time.time())}"
retried_ok = 0
acked = open("/tmp/acked.log", "a", buffering=1)   # inside the container: a shared folder dropped lines
while not os.path.exists(f"{ctl}/stop"):
    want = open(f"{ctl}/endpoint").read().strip()
    try:
        if session is None or want != host:
            if session: session.close()
            session = mysql.get_classic_session({"host": want, "user": "app", "password": pw, "schema": "issuing"})
            host = want
        ref = f"{RUN}-{seq:08d}"
        session.run_sql("INSERT INTO authorisations (card_id,amount_minor,currency,response_code,merchant_ref,authorised_at,request_id) VALUES (?,?,'EUR','00','LIVE',NOW(3),?)", [1 + seq % 50000, 100 + seq % 900, ref])
        acked.write(f"{time.time():.3f} {host} {ref}\n")
        seq += 1
        time.sleep(0.02)
    except Exception as e:                       # refused or dropped: retry the same payment
        if "Duplicate entry" in str(e):          # it committed but the reply was lost: not a new payment
            acked.write(f"{time.time():.3f} {host} {ref}\n"); retried_ok += 1; seq += 1
            continue
        if "session" in globals() and session:
            try: session.close()
            except Exception: pass
        session = None
        time.sleep(0.05)
