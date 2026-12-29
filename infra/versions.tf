# Raw google_* resources, not CFT modules: the locked design (TRD Landing Zone ADR) requires one flat root module with no submodules so terraform test can assert exact counts and attributes.

terraform {
  # >= 1.7 is required for mock_provider in terraform test.
  required_version = ">= 1.7"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 6.0"
    }
  }

  # Default: local state (terraform.tfstate in infra/, gitignored). Do not lose
  # it before `terraform destroy` has run.
  #
  # Optional remote state: uncomment, set the bucket, then run
  # `terraform init -migrate-state`.
  #
  # backend "gcs" {
  #   bucket = "REPLACE-with-state-bucket"
  #   prefix = "orders-migration-test/infra"
  # }
}
