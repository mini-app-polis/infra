# Its own state, beside the root's in the same bucket. Only the apply job
# plans and applies this root: reading an organisation ruleset back takes
# the organisation's Administration write permission, which the plan job's
# read App does not have and should not. It reads the root's outputs
# instead of restating them (main.tf).
terraform {
  backend "s3" {
    bucket       = "mini-app-polis-tfstate-400200465748"
    key          = "rulesets.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true
  }
}
