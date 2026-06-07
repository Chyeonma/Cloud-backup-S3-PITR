125. Cloud-Native Backup/Restore: "Disaster Recovery S3"
● Dataset: Financial_Logs (500MB).
● The Task: Automate a distributed backup that chunks the DB and uploads it to an
S3-compatible bucket (like MinIO).
● Analysis: Test a "Point-in-Time Recovery" (PITR).
● Metric: Recovery Point Objective (RPO)—how much data is lost if a crash occurs
between backups?