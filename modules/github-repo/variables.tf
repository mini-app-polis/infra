variable "name" {
  description = "The repository's name in mini-app-polis."
  type        = string
}

variable "visibility" {
  description = "public, or private for a repository that must not be public."
  type        = string
  default     = "public"

  validation {
    condition     = contains(["public", "private"], var.visibility)
    error_message = "visibility is public or private."
  }
}

variable "archived" {
  description = "Whether the repository is archived (read-only). Archiving keeps the repository and its history; GitHub's API cannot unarchive."
  type        = bool
  default     = false
}

variable "auto_init" {
  description = "Whether GitHub makes main's first commit when it creates the repository. A repository created here needs one, or the dev branch has nothing to start from; an imported one already has history, and the setting only acts on create."
  type        = bool
  default     = false
}

variable "dev_branch" {
  description = "Whether the repository has a dev branch (the fleet's integration branch)."
  type        = bool
  default     = true
}

variable "has_wiki" {
  description = "Whether the wiki is on. The fleet's shape is off."
  type        = bool
  default     = false
}

variable "default_workflow_permissions" {
  description = "The GITHUB_TOKEN's default permissions in workflows: write (the fleet's shape) or read."
  type        = string
  default     = "write"

  validation {
    condition     = contains(["read", "write"], var.default_workflow_permissions)
    error_message = "default_workflow_permissions is read or write."
  }
}

variable "protect_main" {
  description = "Whether the repository carries the fleet's protect-main ruleset. A private repository cannot on the free plan."
  type        = bool
  default     = true
}

variable "main_requires_pull_request" {
  description = "Whether a change reaches the default branch only through a pull request (no review required)."
  type        = bool
  default     = false
}

variable "main_required_checks" {
  description = "Check names a pull request into the default branch must pass, as GitHub Actions reports them (e.g. \"security / secret scan\")."
  type        = list(string)
  default     = []
}

variable "main_bypass_app_ids" {
  description = "Numeric IDs of GitHub Apps that may push to the default branch past the pull-request and check rules, such as the App a release pushes with."
  type        = list(number)
  default     = []
}

variable "production_environment" {
  description = "Whether the repository has the `production` environment, deployable from main only: every repository on the canonical pipeline that runs a job in it."
  type        = bool
  default     = true
}

variable "production_admins_bypass" {
  description = "Whether an administrator may deploy to `production` past its branch policy."
  type        = bool
  default     = true
}
