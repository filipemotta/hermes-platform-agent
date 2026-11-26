# Something to destroy: built-in resources, local state, no provider to download.
terraform {
  required_version = ">= 1.9"
}

resource "terraform_data" "database" {
  input = "pretend this is the production database"
}

resource "terraform_data" "network" {
  input = "pretend this is the production network"
}
