# Public documentation repository

Keep public product documentation in docs and the organization summary in profile/README.md. Use only approved brand assets. Never copy private documentation, user data, backups or credentials into this repository. Reuse existing resources and validate links, publication boundaries and CLI contracts before publishing.

Use the single canonical checkout and short task branches. Task changes integrate into the Friday release/YYYY-MM-DD through scripts/github_cli_script.ps1 pr_flow with the full local test gate and head/base evidence. Main promotion requires complete remote CI and human integration. Delete completed task branches after verified integration. Do not publish product releases or deploy from this documentation repository.

An empty repository is initialized on a non-main task branch, validated before its first public push, and seeded onto the current weekly branch as its initial default branch. Record this bootstrap separately; it has no predecessor or PR base. Main creation/promotion stays with the human owner. Do not manufacture an empty main commit to bypass that rule.
