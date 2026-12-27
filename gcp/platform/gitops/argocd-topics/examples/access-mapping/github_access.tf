# =============================================================================
#  github_access.tf —— 用 Terraform 实现「声明式权限映射」的执行器（示例）
# -----------------------------------------------------------------------------
#  ★ 这个文件是**执行器**的产物形态：把 access-map.yaml 渲染成 Terraform 资源，
#    再由 `terraform plan` 给出差异、`terraform apply` 收敛到 GitHub。
#
#  ★★ 一个关键边界（最容易做错的地方）：
#    Terraform **只管结构**（哪些 Team、Team 在哪些仓库上是什么角色、
#    ruleset / environment 怎么配）；
#    **Team 成员**由 IdP 组同步负责（见 access-map.yaml 的 ad_group 字段）。
#    千万不要用 `github_team_members` 去管成员 —— 那是**两个写入者抢同一个对象**，
#    会互相覆盖：IdP 加的人被 Terraform 删掉，Terraform 加的人被 IdP 删掉。
#
#  用法（示意）：
#    terraform init
#    terraform plan  -out=tfplan     # ★ 审批人看的就是这个 diff
#    terraform apply tfplan          # ★ 只应用被批准过的那份 plan
#
#  provider 版本（示意）：
#    terraform { required_providers { github = { source = "integrations/github", version = "~> 6.0" } } }
# =============================================================================

terraform {
  required_providers {
    github = {
      source  = "integrations/github"
      version = "~> 6.0"
    }
  }
}

provider "github" {
  # ★ 凭据由环境变量注入，绝不写进文件、绝不进 Git
  #   export GITHUB_TOKEN=<org admin token>   （或用 GITHUB_APP 的 installation token）
  owner = "google-cloud-project"
}

locals {
  # ── 声明源：access-map.yaml 的 teams 段（此处做最小化展示）────────────────
  #    真实做法：access-map.yaml → `render-access-map.py matrix` → 生成 .tf.json
  #    或用 terragrunt / yq / jq 做模板替换。
  teams = {
    "gcp-projectid-viewer" = {
      privacy   = "closed"
      role      = "pull"
      repos     = ["*"]
    }
    "gcp-projectid-dev" = {
      privacy   = "closed"
      role      = "push"
      repos     = ["gcp-projectid-apps", "gcp-projectid-infra"]
    }
    "gcp-projectid-infradevops" = {
      privacy   = "closed"
      role      = "maintain"
      repos     = ["gcp-projectid-apps", "gcp-projectid-infra"]
    }
    "gcp-projectid-release" = {
      privacy   = "secret"
      role      = "push"
      repos     = ["gcp-projectid-apps", "gcp-projectid-infra"]
    }
    "gcp-projectid-breakglass" = {
      privacy   = "secret"
      role      = "admin"
      repos     = ["*"]
    }
  }

  # ★ 仓库清单（来自 GitHub 现状或另一份声明）
  repos = ["gcp-projectid-apps", "gcp-projectid-infra"]
}

# ── 1. Team 本体 ────────────────────────────────────────────────────────────
resource "github_team" "access" {
  for_each = local.teams

  name        = each.key
  description = "由 access-map.yaml 声明；成员由 IdP 组同步，请勿手工加人"
  privacy     = each.value.privacy

  # ★ 刻意不写 team_id：让 GitHub 分配，避免与声明里的 slug 脱节
}

# ── 2. Team × 仓库 角色 ───────────────────────────────────────────────────
resource "github_team_repository" "access" {
  for_each = {
    for pair in flatten([
      for slug, t in local.teams : [
        for repo in (t.repos == ["*"] ? local.repos : t.repos) : {
          key    = "${slug}/${repo}"
          slug   = slug
          repo   = repo
          role   = t.role
        }
      ]
    ])
    : pair
  }

  team_id    = github_team.access[each.value.slug].id
  repository = each.value.repo
  permission = each.value.role
}

# ── 3. Environment 与部署保护（审批人用 Team，不用个人）───────────────────
resource "github_repository_environment" "prod" {
  for_each = toset(["gcp-projectid-apps"])

  repository  = each.value
  name        = "production"
  wait_timer  = 10
}

resource "github_repository_environment_protection_rule" "prod_reviewers" {
  for_each = toset(["gcp-projectid-apps"])

  repository              = each.value
  environment_name        = "production"
  rule_id                 = "prod-reviewers"
  wait_timer              = 10
  prevent_self_review     = true
  required_reviewers = [
    {
      # ★ 关键：required reviewer 必须是 Team（team_id），不能是人
      reviewer_id   = github_team.access["gcp-projectid-release"].id
      reviewer_type = "Team"
    }
  ]
}

# ── 4. 明确不做的事 ────────────────────────────────────────────────────────
#   ❌ resource "github_team_members" —— 成员归 IdP 组同步管，两个写入者会打架
#   ❌ resource "github_membership"   —— 同样会把 IdP 同步的人删掉
#   ❌ 把 org owner / administration 权限写进 Terraform ——
#      执行器不该有能力改自己的授权边界（提权后门）
