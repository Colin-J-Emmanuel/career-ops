# Adding companies

The default `portals.yml` tracks ~470 boards, mostly European and AI-voice companies.
These lists add US early-career targets and East African fintech/connectivity companies.
They contain **names only**. `discover-ats.mjs` finds each real ATS board, so no
board URL here is guessed.

Run on the VM (it needs network access to the job boards):

```bash
cd ~/career-ops
export CAREER_OPS_ROOT=~/career-data
node discover-ats.mjs --in deploy/companies/us-ai-newgrad.yml --summary   # preview
node discover-ats.mjs --in deploy/companies/us-ai-newgrad.yml --write     # append to portals.yml
node discover-ats.mjs --in deploy/companies/east-africa.yml --write
node validate-portals.mjs && node scan.mjs --dry-run
cd ~/career-data && git add portals.yml && git commit -m "portals: add discovered boards" && git push
```

Companies that don't resolve (Workday-only employers, custom career sites) show up as
unresolved in the summary. Add a `slug:` or `workday:` hint for those and run it again.

`title-filter-newgrad.yml` replaces the default AI-voice keyword list with early-career
engineering titles. It drops Senior/Staff/Lead/Manager/Intern titles and keeps
"Software Engineer II".

For the YC portfolio as a whole, career-ops already has a seed scanner: `npm run scan:yc`.
