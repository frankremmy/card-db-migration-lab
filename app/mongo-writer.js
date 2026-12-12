// Keeps inserting with majority write concern and logs only what was acknowledged.
const fs = require("fs"), d = db.getSiblingDB("issuing"); d.auth("app", process.env.PW);
const run = "LIVE-" + Math.floor(Date.now() / 1000); let seq = 0;
while (!fs.existsSync("/ctl/stop")) {
  const id = `${run}-${String(seq).padStart(8, "0")}`;
  try {
    d.card_events.insertOne({_id: id, card_token: "tok" + seq % 50000, type: "authorisation", at: new Date(), amount: {minor: 100, currency: "EUR"}}, {writeConcern: {w: "majority", wtimeout: 5000}});
  } catch (e) { if (e.code !== 11000) { sleep(50); continue; } }   // 11000 = our own retry already committed
  fs.appendFileSync("/tmp/acked.log", `${Date.now()} ${id}\n`); seq++; sleep(20);
}
