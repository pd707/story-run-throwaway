# Orders (target, PostgreSQL)

Migrations run in order from `sql/migrations`. `V001` is already applied. Stories add the next files.

## Infra

The network and IAP bastion Terraform module lives in [`infra/`](infra/README.md). Its README covers prerequisites, pre-apply checks, apply/destroy, the live read-back script `infra/scripts/verify_live.sh` and the hermetic `terraform test` suite.
