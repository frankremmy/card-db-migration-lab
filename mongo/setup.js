// Replica set, least-privilege roles, validated schema, deterministic data.
const admin = db.getSiblingDB("admin"), iss = db.getSiblingDB("issuing");
admin.createUser({user: "monitor", pwd: process.env.MON_PW, roles: ["clusterMonitor", {role: "read", db: "local"}]});
iss.createRole({role: "issuingApp", roles: [], privileges: [{resource: {db: "issuing", collection: ""}, actions: ["find", "insert"]}]});
iss.createUser({user: "app", pwd: process.env.APP_PW, roles: ["issuingApp"]});
// Card events are the document-shaped part of the data: each event type carries different fields.
iss.createCollection("card_events", {validator: {$jsonSchema: {
  bsonType: "object", required: ["card_token", "type", "at"],
  properties: {card_token: {bsonType: "string"}, type: {enum: ["issued", "pin_change", "authorisation", "dispute"]}, at: {bsonType: "date"},
               pan: {not: {}}, cvv: {not: {}}}}}});          // refuse card numbers and CVVs outright
const types = ["issued", "pin_change", "authorisation", "authorisation", "authorisation", "dispute"];
let batch = [];
for (let i = 0; i < 200000; i++) {
  const t = types[(i * 7919) % 6], d = {_id: i, card_token: "tok" + (i * 104729) % 50000, type: t, at: new Date(Date.UTC(2026, 0, 1) + i * 120000)};
  if (t === "authorisation") d.amount = {minor: 100 + (i * 31) % 50000, currency: ["EUR", "USD", "SGD"][i % 3]};
  if (t === "dispute") d.dispute = {reason: "fraud", stage: 1 + i % 3};
  batch.push(d);
  if (batch.length === 5000) { iss.card_events.insertMany(batch, {ordered: false, writeConcern: {w: "majority"}}); batch = []; }
}
print("card_events: " + iss.card_events.countDocuments({}));
try { iss.card_events.insertOne({card_token: "x", type: "issued", at: new Date(), cvv: "123"}); print("FAIL: cvv accepted"); quit(1); }
catch (e) { if (e.code !== 121) throw e; print("document containing a CVV rejected: " + e.message); }
const q = {card_token: "tok1234", at: {$gte: ISODate("2026-03-01")}};
const show = (l) => { const s = iss.card_events.find(q).sort({at: -1}).explain("executionStats").executionStats; print(`${l}: ${s.totalDocsExamined} documents examined for ${s.nReturned} returned, ${s.executionTimeMillis} ms`); };
show("before index");
iss.card_events.createIndex({card_token: 1, at: -1});   // equality first, then sort/range
show("after index");
