# Running career-ops on Oracle Cloud for $0

Every morning at about 7:15am New York time, an Always Free Oracle VM:

1. scans the job boards in `portals.yml` (no LLM calls, costs nothing),
2. scores up to 15 new postings against `cv.md` on Gemini's free tier,
3. pushes the reports and tracker to a **private** GitHub repo, so I can read them from my phone.

```
 systemd timer ──► career-ops-daily.sh
                     ├─ git pull   career-data (private)
                     ├─ node scan.mjs                  exit 2 = every board failed → stop
                     ├─ node batch-evaluate-gemini.mjs --limit 15 --concurrency 1
                     └─ git push   career-data         always runs, even after a failure
```

## Why it's split into two repos

| Repo | Visibility | Holds |
|---|---|---|
| `career-ops` (fork) | public | code, including this folder |
| `career-data` | **private** | `cv.md`, `config/profile.yml`, `portals.yml`, `data/`, `reports/` |

A GitHub fork is always public, and the CV, tracker and reports are personal data.
career-ops already supports a separate data folder (`CAREER_OPS_ROOT`, see
`DATA_CONTRACT.md`), so the VM keeps the two apart, and the data repo
doubles as the backup.

## Why it stays free

- **Shape:** `VM.Standard.A1.Flex` (Arm), 1 OCPU / 6 GB. The Always Free allowance is 4 OCPU / 24 GB in total.
  Pay-as-you-go is enabled only because Always Free accounts often can't get A1 capacity; Always Free resources stay free on PAYG.
- **Budget alert:** $1/month, so anything billable I create by mistake shows up within a day.
- **LLM:** Gemini free tier. `EVAL_LIMIT` caps how many postings get scored per run.
- **Alerts:** ntfy.sh (free, no account).

## Setup (about 30 minutes)

**1. Oracle account (only I can do this, since it needs my card)**
- Sign up at oracle.com/cloud/free. Choose the home region carefully: it can't be changed later, and A1 capacity varies by region.
- Upgrade to Pay As You Go (Billing → Upgrade).
- Billing & Cost Management → Budgets → create a **$1** monthly budget with an email alert at 100%.

**2. VM**
- Compute → Instances → Create. Image: **Canonical Ubuntu 24.04** (aarch64). Shape: **Ampere VM.Standard.A1.Flex**, 1 OCPU, 6 GB.
  Check that the console labels it *Always Free-eligible*.
- Paste my laptop's SSH public key. Keep the default boot volume (≤ 200 GB total is free).
- No inbound ports beyond SSH (22). The job only makes outbound requests.

**3. Private data repo**
- On GitHub, create an empty **private** repo, `career-data`.
- From the laptop, push `cv.md`, `config/profile.yml` (from `config/profile.example.yml`) and `portals.yml`
  (from `templates/portals.example.yml`) into it.

**4. Bootstrap**
```bash
ssh ubuntu@<vm-ip>
curl -fsSLO https://raw.githubusercontent.com/Colin-J-Emmanuel/career-ops/main/deploy/oracle/bootstrap.sh
bash bootstrap.sh Colin-J-Emmanuel career-data
```
The first run stops and prints a deploy key. Add it to `career-data` → Settings → Deploy keys,
with **Allow write access** ticked, then run the script again. It then asks for the Gemini key
and an optional ntfy topic.

**5. First run**
```bash
sudo systemctl start career-ops.service
journalctl -u career-ops -f
```

## Day to day

| I want to… | Command (on the VM) |
|---|---|
| see when it runs next | `systemctl list-timers career-ops.timer` |
| read the last run | `journalctl -u career-ops -n 200 --no-pager` |
| run it now | `sudo systemctl start career-ops.service` |
| score more per day | edit `EVAL_LIMIT` in `~/.config/career-ops/env` |
| update the code | `cd ~/career-ops && git pull && npm ci` |
| add companies | edit `portals.yml` in `career-data` from anywhere; the next run pulls it |

## Failure behaviour

| What happens | Result |
|---|---|
| Network down, every board fails | scan exits 2, no evaluation, unit marked failed, phone alert |
| One board down | scan still exits 0 and the other boards are processed |
| Gemini per-minute limit, 5xx, network blip | retried with capped, jittered backoff that follows Gemini's retry hint |
| Gemini **daily** quota used up | no new offers are started, the rest stay pending for tomorrow, exit 75 → logged as OK, phone note |
| Bad key, bad request, any other offer failure | that offer stays pending, exit 1 → unit marked failed, phone alert; reports already written are still pushed |
| Run still going when the next one starts | the second run sees the lock and exits 0 |
| VM was off at 7:13 | `Persistent=true` runs it once at boot |
| Run hangs | systemd kills it after 2 h |
