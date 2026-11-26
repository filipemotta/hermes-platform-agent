# The quota of the shop namespace. It already exists (the lab creates it with a
# limit of 10 pods, the way a pipeline would have), so the configuration imports
# it and the plan compares it with the cluster without any remote state.
# The provider uses the in-cluster ServiceAccount: a plan or an apply can do
# exactly what that identity can do.
terraform {
  required_version = ">= 1.9"
  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "3.5.0"
    }
  }
}

provider "kubernetes" {}

import {
  to = kubernetes_resource_quota_v1.shop
  id = "shop/shop"
}

resource "kubernetes_resource_quota_v1" "shop" {
  metadata {
    name      = "shop"
    namespace = "shop"
  }
  spec {
    hard = {
      pods = 20
    }
  }
}
