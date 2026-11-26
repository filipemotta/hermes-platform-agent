# gitops

Desired state of the platform. Argo CD applies `apps/shop/overlays/prod` from `main`;
`infra/` is Terraform, planned from the conversation and applied by people.
`main` only changes through a pull request approved by `oncall`.
