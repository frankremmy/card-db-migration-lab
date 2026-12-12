"""Allow-listed job runner. Rundeck may ask for a job by NAME; it cannot send a command.
Database credentials live here, not in Rundeck. Runs on MySQL Shell's built-in Python."""
import hmac, os, subprocess
from http.server import BaseHTTPRequestHandler, HTTPServer
JOBS = {"mysql-backup", "mysql-restore-test", "mysql-replication-check"}
TOKEN = os.environ["RUNNER_TOKEN"]
class H(BaseHTTPRequestHandler):
    def do_POST(self):
        job = self.path.removeprefix("/run/")
        if not hmac.compare_digest(self.headers.get("X-Runner-Token", ""), TOKEN): return self.reply(401, "bad token\n")
        if job not in JOBS: return self.reply(404, "unknown job\n")
        p = subprocess.run(["bash", f"/ops/jobs/{job}.sh"], capture_output=True, text=True, timeout=900, env={**os.environ, "LC_ALL": "C"})
        self.reply(200 if p.returncode == 0 else 500, p.stdout + p.stderr)
    def reply(self, code, text):
        b = text.encode(); self.send_response(code); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def log_message(self, f, *a): print(self.address_string(), f % a, flush=True)
HTTPServer(("0.0.0.0", 8080), H).serve_forever()
