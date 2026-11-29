# Verified Security Pipeline

Team 13, CS 6620 Fundamentals of Cloud Computing, Fall 2026.

Two security tools scan the same commit. A finding is reported as **Confirmed**
only when both of them agree, and **Suspected** when only one does.

A warning from a single tool is noise, and teams learn to ignore it. A warning
that two independent tools agree on is worth someone's time. Everything in this
repository is machinery for telling those two apart without a human in the loop.

## How a commit moves through it

1. A pull request opens. GitHub Actions runs the static scanner against the
   changed files only. A HIGH finding blocks the merge.
2. On merge, the test target image is built and pushed to Docker Hub, tagged
   with the full commit SHA.
3. Every hour, cron on an EC2 instance pulls that exact image by SHA and runs
   both the static scan and the penetration test against it.
4. Both reports upload to S3 as `sast/<sha>.json` and `pentest/<sha>.json`.
5. Each upload triggers a Lambda. It reads both reports, labels every finding
   Confirmed or Suspected, writes `verified/<sha>.json`, and indexes one row per
   commit in DynamoDB with a conditional write.
6. A commit with new Confirmed findings publishes to SNS and the team is emailed.
7. The dashboard rebuilds from the verified reports and serves on port 80.

Pairing the two reports by commit SHA is what makes step 5 possible. The Lambda
is triggered by one file but needs both, so it looks up its partner by name.

## Layout

| Path | What is in it |
| --- | --- |
| `.github/workflows/` | The SAST gate on pull requests, and the image publish on merge |
| `infra/` | Terraform for the whole account: VPC, EC2, Lambda, S3 triggers, SNS, alarms, honeypot |
| `scripts/` | `run-scan.sh` for the hourly run, and the dashboard renderer |
| `tools/sast/` | The static scanner and its rules |
| `tools/pentest/` | The penetration test that attacks the running target |
| `lambda/` | The correlation function |
| `docker-compose.yml` | The three containers and their memory limits |

## Infrastructure

Twenty-five resources under Terraform, with state in S3 and a lockfile so two
people cannot apply at once. One VPC with a public subnet and a separate
honeypot subnet behind its own network ACL. No NAT gateway anywhere.

The main instance configures itself from user data. Docker, Compose, the repo
clone, cron and the first scan, with no manual step.

The honeypot is a separate instance whose security group has no outbound rules
at all. It answers on port 22 like an SSH server and records who connects. Its
log is served on port 2222 and only the main instance can reach it. It has no
IAM role and no SSH key, so there is no way in and nothing it can call out to.

## Where we landed

| Promised | Target | Actual |
| --- | --- | --- |
| A pull request with a planted password is blocked | 60 s | 13 s |
| An alert email arrives after a new Confirmed finding | 5 min | Under 1 min |
| Outbound connections from the honeypot | 0 | No egress rules at all |
| SQL and NoSQL injection both labeled Confirmed | 2 of 2 | SQL confirmed, NoSQL still Suspected |

NoSQL stays Suspected because the penetration test catches the login bypass but
the static scanner cannot see it in the test target, which fakes the bypass
without a real database call. One tool agreeing is Suspected by definition. We
would rather report that honestly than loosen the rule to hit the number.

## Running it

Terraform needs credentials for the AWS account and runs from `infra/`. The
hourly scan needs no intervention once the instance is up. The dashboard is at
port 80 of the main instance, whose public address changes whenever the lab
environment restarts.

## Team

| | |
| --- | --- |
| Neeraj Kumar | CI gate, image publish, scan runner, alerts |
| Soumya Iyer | Containers, penetration test, correlation Lambda, dashboard |
| Tejas Shivaprasad | AWS infrastructure, Terraform, networking, honeypot |

Built for CS 6620, Fall 2026.
Repo: github.com/neera-jk/verified-security-pipeline
Repo: github.com/neera-jk/verified-security-pipeline
